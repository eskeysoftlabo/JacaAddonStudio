import JacaCore
import SwiftUI

struct AddonDetail: View {
    @Environment(AppModel.self) private var model
    let id: UUID
    @State private var showCreateRepository = false
    @State private var publishing: Creation?
    @State private var showFiles = false
    @State private var showChanges = false

    private var addon: AddonRecord { model[id] ?? AddonRecord(projectPath: "/", folderPath: "/") }
    private var scan: Scan? { model.scans[id] }
    private var run: Run? { model.runs[id] }
    private var locked: Bool { run?.running == true }

    private func binding<T>(_ path: WritableKeyPath<AddonRecord, T>) -> Binding<T> {
        Binding(get: { addon[keyPath: path] }, set: { value in model.update(id) { $0[keyPath: path] = value } })
    }

    var body: some View {
        Form {
            Section { sourceSection } header: { banner }
            Section("Bethesda.net") { bethesdaSection }
            if addon.useBethesda && addon.target == .new {
                Section("新規登録") { newSection }
            }
            Section(addon.target == .new ? "最初のリリース" : "リリース") { releaseSection }
            Section("GitHub") { githubSection }
        }
        .formStyle(.grouped)
        .disabled(locked)
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .navigationTitle(model.title(of: addon))
        .task(id: addon.contentID) { if let c = addon.contentID, model.releases[c] == nil { await model.loadReleases(c) } }
        .sheet(isPresented: $showCreateRepository) { CreateRepositorySheet(id: id) }
        .confirmationDialog("「\(publishing?.title ?? "")」を公開しますか？",
                            isPresented: .init(get: { publishing != nil }, set: { if !$0 { publishing = nil } })) {
            Button("公開する") { if let p = publishing { Task { await model.publish(p) } } }
        } message: { Text("すぐに Bethesda.net で誰でも見られるようになります。") }
        .confirmationDialog("バージョン \(addon.version) の未公開リリースがすでにあります",
                            isPresented: .init(get: { model.draftConflict == id }, set: { if !$0 { model.draftConflict = nil } })) {
            Button("未公開リリースを削除して作り直す", role: .destructive) { model.upload(id, replaceDraft: true) }
        } message: { Text("前回の途中で止まったアップロードか、公式ツールで作った下書きです。削除すると元に戻せません。") }
    }

    // MARK: Header

    private var banner: some View {
        HStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 60, height: 60)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.title(of: addon)).font(.title2.bold()).foregroundStyle(Color.jacaPaleGold).lineLimit(2)
                HStack(spacing: 8) {
                    if let creation = model.creation(for: addon) {
                        Text(creation.category)
                        Text("・")
                        Text(creation.stateLabel)
                    } else if addon.target == .new { Text("まだ登録されていません") } else { Text(addon.folderURL.lastPathComponent) }
                }
                .font(.callout).foregroundStyle(.white.opacity(0.8))
            }
            Spacer()
            if let c = model.creation(for: addon) {
                if c.canPublish {
                    Button("公開する…") { publishing = c }.buttonStyle(.gold).disabled(model.switching.contains(c.id))
                }
                Link(destination: c.webURL) { Image(systemName: "arrow.up.right.square") }
                    .foregroundStyle(Color.jacaPaleGold).help("Bethesda.net で開く")
            }
        }
        .padding(16)
        .background(LinearGradient(colors: [.jacaNavy, Color(.sRGB, red: 0.13, green: 0.18, blue: 0.33)], startPoint: .leading, endPoint: .trailing),
                    in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.jacaPaleGold.opacity(0.45)) }
        .textCase(nil)
        .padding(.bottom, 8)
    }

    // MARK: Sections

    @ViewBuilder private var sourceSection: some View {
        LabeledContent("ソース") {
            HStack {
                Text((addon.folderPath as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.head).textSelection(.enabled)
                Button { NSWorkspace.shared.activateFileViewerSelecting([addon.folderURL]) } label: { Image(systemName: "folder") }
                    .buttonStyle(.borderless).help("Finder で表示")
            }
        }
        if let candidates = scan?.candidates, candidates.count > 1 {
            Picker("アドオンのフォルダ", selection: Binding(
                get: { addon.folderURL.standardizedFileURL.path }, set: { path in model.useFolder(URL(fileURLWithPath: path, isDirectory: true), for: id) })) {
                ForEach(candidates, id: \.path) { Text($0.lastPathComponent).tag($0.standardizedFileURL.path) }
            }
        }
        if let error = scan?.error { Label(error, systemImage: "xmark.octagon.fill").foregroundStyle(.red) }
        if let folder = scan?.folder, let excluded = scan?.excluded {
            let files = folder.included(excluding: excluded)
            DisclosureGroup(isExpanded: $showFiles) {
                ForEach(folder.topLevelEntries, id: \.name) { entry in
                    Toggle(isOn: Binding(get: { !excluded.contains(entry.name) }, set: { model.setExcluded(entry.name, !$0, for: id) })) {
                        HStack {
                            Image(systemName: entry.isFolder ? "folder" : "doc").foregroundStyle(.secondary).frame(width: 18)
                            Text(entry.name)
                            Spacer()
                            Text(entry.isFolder ? "\(entry.count) ファイル・\(size(entry.size))" : size(entry.size)).foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.checkbox)
                }
            } label: {
                LabeledContent("アップロードするファイル") {
                    Text("\(files.count) ファイル・\(size(files.reduce(0) { $0 + $1.size }))"
                         + (excluded.isEmpty ? "" : "（\(excluded.count) 項目を除外）"))
                }
            }
            ForEach(scan?.issues ?? []) { issue in
                Label(issue.message, systemImage: issue.blocking ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(issue.blocking ? .red : .orange).font(.callout)
            }
        }
    }

    @ViewBuilder private var bethesdaSection: some View {
        Toggle("Bethesda.net にアップロードする", isOn: binding(\.useBethesda))
        if addon.useBethesda {
            Picker("登録先", selection: Binding<String>(
                get: { addon.target == .new ? "new" : addon.contentID ?? "" },
                set: { value in
                    if value == "new" { model.setNew(id) }
                    else if let c = model.creations.first(where: { $0.id == value }) { model.link(id, to: c) }
                })) {
                if addon.target == .undecided { Text("選んでください").tag("") }
                Text("新しいアドオンとして登録").tag("new")
                Divider()
                if let c = addon.contentID, !model.creations.contains(where: { $0.id == c }) { Text(addon.contentTitle ?? c).tag(c) }
                ForEach(model.creations) { Text($0.title).tag($0.id) }
            }
            if model.account == nil {
                Button("サインインして登録済みのアドオンを読み込む…") { model.showLogin = true }
            } else if model.loading { ProgressView().controlSize(.small) }
            if let known = addon.contentID.flatMap({ model.releases[$0] }), let latest = known.first(where: \.published) {
                LabeledContent(model.creation(for: addon)?.isPublic == false ? "以前公開したバージョン" : "公開中の最新バージョン", value: latest.version)
            }
            if let c = model.creation(for: addon) { VisibilityRow(creation: c) }
            Toggle(isOn: binding(\.publish)) {
                Text("検査に合格したら自動で公開する")
                Text("オフにすると下書きのまま残り、あとから「公開する」ボタンで公開できます。")
            }
        }
    }

    @ViewBuilder private var newSection: some View {
        TextField("名前", text: binding(\.newTitle), prompt: Text("ゲーム内の一覧に表示される名前"))
        Picker("カテゴリー", selection: binding(\.newCategory)) {
            Text("選んでください").tag("")
            ForEach(model.categories, id: \.self) { Text($0).tag($0) }
        }
        editor("Overview", binding(\.newOverview), limit: 500, height: 64, prompt: "アドオンを一言で説明")
        editor("Description", binding(\.newDescription), limit: 10_000, height: 160, prompt: "アドオンの詳しい説明")
    }

    @ViewBuilder private var releaseSection: some View {
        TextField("バージョン", text: binding(\.version), prompt: Text("1.0.0"))
        if let v = scan?.folder?.manifest.version, !v.isEmpty, v != addon.version.trimmingCharacters(in: .whitespaces) {
            HStack {
                Label("マニフェストのバージョンは \(v) です", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
                Spacer()
                Button("\(v) にする") { model.update(id) { $0.version = v } }
            }
        }
        editor(addon.target == .new ? "リリースの Description" : "Description", binding(\.note), limit: 10_000, height: 130, prompt: "このバージョンの変更点")
    }

    @ViewBuilder private var githubSection: some View {
        Toggle("GitHub にプッシュする", isOn: binding(\.useGitHub))
        if addon.useGitHub {
            if let git = scan?.git {
                if git.remote != nil {
                    LabeledContent("リポジトリ") {
                        if let url = git.webURL { Link(url.path.trimmingCharacters(in: ["/"]) + " (\(git.branch ?? "-"))", destination: url) }
                        else { Text("origin (\(git.branch ?? "-"))") }
                    }
                } else {
                    LabeledContent("GitHub リポジトリがまだありません") { Button("作成…") { showCreateRepository = true } }
                }
                if git.changes.isEmpty {
                    Text(git.unpushed > 0 ? "新しい変更はありません（未プッシュのコミット \(git.unpushed) 件を送ります）" : "新しい変更はありません").foregroundStyle(.secondary)
                } else {
                    DisclosureGroup(isExpanded: $showChanges) {
                        ForEach(git.changes) { change in
                            Toggle(isOn: Binding(get: { model.unchecked[id]?.contains(change.path) != true }, set: { model.setChecked(change.path, $0, for: id) })) {
                                HStack {
                                    Text(kind(change.kind).0).font(.caption.bold()).foregroundStyle(kind(change.kind).1).frame(width: 34, alignment: .leading)
                                    Text(change.path).lineLimit(1).truncationMode(.middle)
                                    if change.looksSecret { Label("秘密情報の可能性", systemImage: "key.fill").foregroundStyle(.orange).font(.caption) }
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    } label: {
                        LabeledContent("コミットする変更", value: "\(model.checkedChanges(id).count) / \(git.changes.count) ファイル")
                    }
                    LabeledContent("コミットメッセージ") {
                        Text(model.commitMessage(addon)).lineLimit(3).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    }
                }
            } else if scan != nil {
                LabeledContent("Git リポジトリがまだありません") { Button("GitHub リポジトリを作成…") { showCreateRepository = true } }
            }
        }
    }

    private func kind(_ k: GitChange.Kind) -> (String, Color) {
        switch k {
        case .added: return ("追加", .green)
        case .modified: return ("変更", .blue)
        case .deleted: return ("削除", .red)
        case .conflicted: return ("競合", .orange)
        }
    }

    private func size(_ bytes: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }

    private func editor(_ title: String, _ text: Binding<String>, limit: Int, height: CGFloat, prompt: String) -> some View {
        let count = text.wrappedValue.utf16.count
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text("\(count.formatted()) / \(limit.formatted())").font(.caption.monospacedDigit()).foregroundStyle(count > limit ? .red : .secondary)
            }
            TextEditor(text: text)
                .font(.body).scrollContentBackground(.hidden).padding(6).frame(minHeight: height)
                .accessibilityLabel(title)
                .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator) }
                .overlay(alignment: .topLeading) {
                    if text.wrappedValue.isEmpty { Text(prompt).foregroundStyle(.tertiary).padding(.leading, 11).padding(.top, 6).allowsHitTesting(false) }
                }
        }
    }

    // MARK: Footer

    private var buttonTitle: String {
        guard addon.useBethesda else { return "GitHub にプッシュ" }
        return (addon.target == .new ? "登録して" : "") + (addon.publish ? "アップロード・公開" : "アップロード（下書き）")
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            if let run { RunView(run: run, close: { model.dismissRun(id) }).padding([.horizontal, .top], 16) }
            HStack(alignment: .center, spacing: 12) {
                let problems = locked ? [] : model.problems(id)
                if let first = problems.first {
                    Label(first + (problems.count > 1 ? "（ほか \(problems.count - 1) 件）" : ""), systemImage: "info.circle")
                        .foregroundStyle(.secondary).font(.callout).lineLimit(2).help(problems.joined(separator: "\n"))
                }
                Spacer()
                if locked {
                    Button("中止") { model.cancel(id) }
                } else {
                    if let run, run.bethesdaDone, run.error != nil {
                        Button("GitHub へのプッシュだけ再試行") { model.upload(id, onlyGitHub: true) }
                    }
                    Button { model.upload(id) } label: {
                        Label(buttonTitle, systemImage: "arrow.up.circle.fill").padding(.horizontal, 6)
                    }
                    .buttonStyle(.gold).controlSize(.large).keyboardShortcut(.return, modifiers: .command)
                    .disabled(!problems.isEmpty)
                }
            }
            .padding(16)
        }
        .background(.bar)
    }
}

struct RunView: View {
    let run: Run
    let close: () -> Void
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(run.running ? "\(run.version) を送信しています" : run.error == nil ? "\(run.version) の送信が完了しました" : "完了できませんでした").font(.headline)
                Spacer()
                if !run.running { Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.borderless).help("閉じる") }
            }
            // Bounded and scrolling: a tall panel would otherwise push the window's content past its edges.
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    if let error = run.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                    ForEach(run.steps) { row($0, run.states[$0] ?? .waiting) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(contentHeight, 250))
        }
    }

    @ViewBuilder private func row(_ step: UploadStep, _ state: StepState) -> some View {
        HStack(spacing: 8) {
            Group {
                switch state {
                case .waiting: Image(systemName: "circle").foregroundStyle(.tertiary)
                case .running: ProgressView().controlSize(.mini)
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .warning: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                }
            }.frame(width: 18)
            Text(step.title).foregroundStyle(state == .waiting ? .secondary : .primary)
            Spacer()
            switch state {
            case .running(let value?): ProgressView(value: min(value, 1)).frame(width: 160)
            case .done(let text), .warning(let text): Text(text).foregroundStyle(.secondary).lineLimit(1)
            default: EmptyView()
            }
        }
        .font(.callout)
    }
}

struct CreateRepositorySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: UUID
    @State private var name = ""
    @State private var isPrivate = true
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("GitHub リポジトリを作成").font(.title2.bold())
            Form {
                LabeledContent("アカウント", value: model.githubAccount ?? "GitHub CLI にサインインしていません")
                TextField("リポジトリ名", text: $name)
                Picker("公開範囲", selection: $isPrivate) { Text("非公開").tag(true); Text("公開").tag(false) }.pickerStyle(.segmented)
                LabeledContent("フォルダ", value: ((model[id]?.projectPath ?? "") as NSString).abbreviatingWithTildeInPath)
            }
            Text("フォルダを Git リポジトリにし、.gitignore がなければ追加します。ファイルが送られるのは、次にアップロードボタンを押したときです。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("キャンセル", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("作成") {
                    working = true
                    Task { _ = await model.createRepository(for: id, name: name, isPrivate: isPrivate); working = false; dismiss() }
                }
                .buttonStyle(.gold).keyboardShortcut(.defaultAction)
                .disabled(working || model.githubAccount == nil || name.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) == nil)
            }
        }
        .padding(22).frame(width: 480)
        .onAppear { name = model[id]?.projectURL.lastPathComponent ?? "" }
    }
}
