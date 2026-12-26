#!/usr/bin/env python3
"""A stand-in for api.bethesda.net, for tests only. Prints its port, then serves until killed.
   mock_bnet.py [port]     sign in with any name and the password "test-password"
Follows the request shapes of ZOS's ESO Add-On Uploader and answers 400 to anything else."""
import hashlib, html, io, json, sys, time, uuid, zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

PLATFORMS = ["WINDOWS", "PLAYSTATION5", "XBOXSERIESX"]
contents, uploads, log = {}, {}, []
settings = {"fail_check": False, "ttl": 7200, "fail_put": 0, "unpublished_status": "STATUS_BINARY_PASSED",
            "publish_delay": 0}                          # list requests until a publish shows


def add_content(title, category, overview="", description="", published=()):
    cid = str(uuid.uuid4())
    contents[cid] = {"content_id": cid, "title": title, "categories": [category], "overview": overview,
                     "description": description, "ctime": int(time.time()), "utime": int(time.time()),
                     "status": "STATUS_SUCCESS" if published else "STATUS_INITIAL", "live": bool(published),
                     "polls": 0, "notes": [{"note_id": str(uuid.uuid4()), "version_name": v, "note": "", "published": True,
                                            "ctime": int(time.time())} for v in published]}
    return cid


add_content("PinkB's Reticle", "UI Graphics", "Reticle", "Reticle", ["1.0.0"])
add_content("PinkB's Tetris", "Miscellaneous", "Tetris", "Tetris", ["1.15.0", "1.16.0"])


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a): pass

    def reply(self, status, response=None, code=2000, message="success"):
        data = json.dumps({"platform": {"code": code, "message": message, "response": response}}).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def handle_any(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        url = urlparse(self.path)
        q = {k: v[0] for k, v in parse_qs(url.query).items()}
        parts = [p for p in url.path.split("/") if p]
        m = self.command
        if parts[0] == "_test":
            if m == "PUT": settings.update(json.loads(raw))
            return self.reply(200, {"log": log, "contents": list(contents.values()),
                                    "uploads": [{k: v for k, v in u.items() if k != "parts"} for u in uploads.values()]})
        if parts[0] == "s3":
            log.append(f"PUT s3 {parts[2]}")
            if settings["fail_put"] > 0:
                settings["fail_put"] -= 1
                return self.reply(503, None, 1, "slow down")
            up = uploads[parts[1]]
            if hashlib.md5(raw).hexdigest() != up["digests"][parts[2]] or "authorization" in self.headers or "x-session-token" in self.headers:
                return self.reply(403, None, 1, "bad part")
            up["parts"][int(parts[2])] = raw
            return self.reply(200)
        body = json.loads(raw) if raw else {}
        log.append(f"{m} {url.path}")
        if parts[0] == "session":
            if parts[1] == "login":
                if body.get("password") != "test-password" or not self.headers.get("x-src-fp") or not self.headers.get("x-bnet-key"):
                    return self.reply(401, None, 4000, "invalid login")
            return self.reply(200, {"session_token": "token-" + str(len(log)), "buid": "b", "refresh_time": str(int(time.time()) + settings["ttl"])})
        if not self.headers.get("x-bnet-key"): return self.reply(403, None, 1, "no key")
        parts = parts[2:]
        if parts[0] == "categories":
            return self.reply(200, {"categories": [{"name": n} for n in ["Utility", "Chat", "Combat", "Libraries", "Miscellaneous", "UI Graphics"]]})
        if not (self.headers.get("x-session-token") or "").startswith("token-"): return self.reply(401, None, 1, "unauthorized")
        if parts == ["content"] and m == "POST":
            if not (body["product"] == "ESO" and body["title"] and body["hardware_platforms"] == PLATFORMS and len(body["categories"]) == 1):
                return self.reply(400, None, 2, "bad content")
            if "badword" in body["title"]: return self.reply(400, None, 100901, "title")
            cid = add_content(body["title"], body["categories"][0], body["overview"], body["description"])
            return self.reply(200, self.view(contents[cid]))
        if parts == ["content", "me"]:
            draft = q["draft"] == "true"
            if not draft:
                for c in contents.values():
                    if c.get("publishing") is not None:
                        c["publishing"] -= 1
                        if c["publishing"] < 0: self.make_public(c)
            items = [self.view(c, draft) for c in contents.values() if (c["status"] != "STATUS_SUCCESS" or not c["live"] if draft else c["live"])]
            start = (int(q["page"]) - 1) * int(q["size"])
            return self.reply(200, {"data": items[start:start + int(q["size"])], "total": len(items), "page": int(q["page"])})
        if parts[0] == "content":
            c = contents.get(parts[1])
            if not c: return self.reply(404, None, 100001, "not found")
            rest = parts[2:]
            if rest == [] and m == "PUT":
                if body.get("hardware_platforms") != PLATFORMS or not 0 < len(body.get("title", "")) <= 255:
                    return self.reply(400, None, 2, "bad content")
                if "badword" in body["title"]: return self.reply(400, None, 100901, "title")
                if c["live"]:                           # a public add-on changes when it is published
                    c["draft_title"] = body["title"]
                    if c["status"] == "STATUS_SUCCESS": c["status"] = "STATUS_BINARY_PASSED"
                else: c["title"] = body["title"]
                return self.reply(200, self.view(c, True))
            if rest == ["minimal"]:
                if c["status"] == "STATUS_CLIENT_UPLOADS_COMPLETE":
                    c["polls"] += 1
                    if c["polls"] >= 2: c["status"] = "STATUS_BINARY_FAILED" if settings["fail_check"] else "STATUS_BINARY_PASSED"
                return self.reply(200, self.view(c))
            if rest == ["status"] and m == "PUT":
                c["status"], c["polls"] = body["status"], 0
                return self.reply(200, {})
            if rest == ["publish"] and m == "PUT":
                if c["status"] != "STATUS_BINARY_PASSED" and (c["live"] or c["status"] != "STATUS_SUCCESS"):
                    return self.reply(400, None, 3, "cannot publish")
                c["status"], c["publishing"] = "STATUS_META_PENDING", settings["publish_delay"]
                if not c["publishing"]: self.make_public(c)
                return self.reply(200, self.view(c))
            if rest == ["publish"] and m == "DELETE":   # which status the real server leaves is not documented
                if not c["live"]: return self.reply(400, None, 3, "not published")
                c["status"], c["live"] = settings["unpublished_status"], False
                c["title"], c["publishing"] = c.pop("draft_title", c["title"]), None
                return self.reply(200, self.view(c))
            if rest == ["upload"]:
                return self.reply(200, {"data": [{"upload_id": u["id"]} for u in uploads.values() if u["content_id"] == parts[1] and u["state"] == "ACTIVE"]})
            if rest and rest[0] == "release-notes":
                if m == "GET":
                    notes = [n for n in c["notes"] if n["published"] != (q["draft"] == "true")]
                    if not notes: return self.reply(404, None, 100001, "not found")
                    return self.reply(200, [{"hardware_platform": p, "release_notes": notes} for p in PLATFORMS])
                if m == "POST":
                    if body["hardware_platforms"] != PLATFORMS: return self.reply(400, None, 2, "platforms")
                    n = {"note_id": str(uuid.uuid4()), "version_name": body["version_name"], "note": body["note"], "published": False, "ctime": int(time.time())}
                    c["notes"].append(n)
                    c["status"] = "STATUS_INITIAL"
                    return self.reply(200, n)
                if m == "DELETE":
                    c["notes"] = [n for n in c["notes"] if n["note_id"] != rest[1]]
                    return self.reply(200, {})
        if parts[0] == "upload":
            if parts[1:] == ["initiate"]:
                uid = str(uuid.uuid4())
                uploads[uid] = {"id": uid, "state": "ACTIVE", "digests": {}, "parts": {}, **body}
                return self.reply(200, {"upload_id": uid})
            if parts[1:] == ["part"]:
                uploads[body["upload_id"]]["digests"][str(body["part_number"])] = body["part_digest"]
                port = self.server.server_address[1]
                return self.reply(200, {"presigned_url": f"http://127.0.0.1:{port}/s3/{body['upload_id']}/{body['part_number']}?X-Sig=a%2Fb"})
            if parts[1:] == ["complete"]:
                u = uploads[body["upload_id"]]
                data = b"".join(u["parts"][i] for i in sorted(u["parts"]))
                if len(data) != u["content_length"] or len(u["parts"]) != u["parts_number"]: return self.reply(400, None, 5, "incomplete")
                u["state"], u["entries"] = "CLIENT_COMPLETE", sorted(zipfile.ZipFile(io.BytesIO(data)).namelist())
                return self.reply(200, {})
            if m == "DELETE":
                uploads[parts[1]]["state"] = "CANCELED"
                return self.reply(200, {})
        self.reply(400, None, 9, "unknown request")

    @staticmethod
    def make_public(c):
        c["status"], c["live"], c["publishing"] = "STATUS_SUCCESS", True, None
        c["title"] = c.pop("draft_title", c["title"])
        for n in c["notes"]: n["published"] = True

    @staticmethod
    def view(c, draft=False):                       # titles come back escaped, like from the real server
        title = c.get("draft_title", c["title"]) if draft else c["title"]
        return {k: v for k, v in c.items() if k not in ("notes", "live", "polls", "publishing", "draft_title")} | {"title": html.escape(title).replace("&#x27;", "&#39;")}

    do_GET = do_POST = do_PUT = do_DELETE = handle_any


server = ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1]) if len(sys.argv) > 1 else 0), Handler)
print(server.server_address[1], flush=True)
server.serve_forever()
