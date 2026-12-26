# JACA Addon Studio

ESO のコンソール向けアドオンを Bethesda.net へアップロードし、同時に GitHub へプッシュする Mac 用アプリです。
ZOS 公式の Windows 版 ESO Add-On Uploader と同じ API を同じ順序で使います。macOS 14 以降、Apple シリコン用。

## 作り方

```bash
scripts/build_app.sh
```

`dist/JACA Addon Studio.app` ができます。必要なのは Xcode と、このフォルダに置いた `ESOAddOnUploader.exe` です。
API のクライアントキーは exe から読み取って `Resources/bnet-client.key` に保存します（exe は実行しません）。
キー、exe、`dist/` は `.gitignore` に入れてあり、リポジトリには含まれません。

## 登録済みのアドオンを紐づける

サインインすると、Bethesda.net に登録済みのアドオンが左の一覧の「登録済み（フォルダ未設定）」に並びます。
「まとめて紐づける…」でソースの親フォルダを選ぶと、名前が一致するものを自動で紐づけます。
作者名の省略（PB's / PinkB's）は同じものとみなします。残りは一覧で選び、フォルダを1つずつ指定します。

## アップロードの流れ

1. ファイルを検証して ZIP を作る
2. GitHub に接続でき、プッシュできる状態かを確認する（ここで問題があれば何も送らない）
3. 新規なら登録し、リリースを作り、アップロードする
4. Bethesda.net の検査を待ち、合格したら公開する（自動公開がオンのとき）
5. 選んだ変更をコミットしてプッシュする

検査に落ちたときは公開もプッシュもしません。GitHub だけ失敗したときは、GitHub だけ再試行できます。

## 公開を取り消す

公開中のアドオンは「状態」の「非公開に戻す…」で取り消せます。Bethesda.net からは削除されず、「公開する…」で公開し直せます。
取り消すと、次のアップロードで自動的に公開されないように自動公開もオフになります。
公開待ちのリリースがある間は取り消せません（公式ツールと同じ条件）。

## テスト

```bash
swift test
```

`scripts/mock_bnet.py` は Bethesda.net の代わりになる模擬サーバーです。画面を試すときは
`scripts/build_app.sh --debug` で作った「JACA Addon Studio TEST」を、環境変数 `JACA_TEST_SERVER`（模擬サーバーの URL）と
`JACA_TEST_DATA`（データの保存先）を付けて起動します。本番用のアプリにこの切り替えは入りません。

## 保存場所

- アドオンの一覧と入力途中の内容: `~/Library/Application Support/JacaAddonStudio/addons.json`
- サインイン情報: ログインキーチェーン（パスワードは選んだときだけ）
