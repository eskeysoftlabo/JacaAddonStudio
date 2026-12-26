import JacaCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar().navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
        } detail: {
            Group { if let id = model.selection, model[id] != nil {
                AddonDetail(id: id).id(id)
            } else if case .creation(let id) = model.selected, let creation = model.unlinked.first(where: { $0.id == id }) {
                CreationDetail(creation: creation).id(id)
            } else if !model.unlinked.isEmpty {
                ContentUnavailableView {
                    Label("ソースのフォルダを紐づけてください", systemImage: "link")
                } description: {
                    Text("Bethesda.net に登録済みのアドオンが \(model.unlinked.count) 本あります。\nソースがまとめて入っている親のフォルダを選ぶと、名前が一致するものを自動で紐づけます。")
                } actions: {
                    Button("まとめて紐づける…") { model.chooseParentFolder() }.buttonStyle(.gold).disabled(model.matching)
                }
            } else {
                ContentUnavailableView {
                    Label("アドオンがありません", systemImage: "folder.badge.plus")
                } description: {
                    Text("アドオンのソースのフォルダを追加してください。\nウインドウにドラッグしても追加できます。")
                } actions: {
                    Button("アドオンを追加…") { model.chooseFolders() }.buttonStyle(.gold)
                }
            } }
            .esoStyle()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { Backdrop() }
            .toolbarBackground(.hidden, for: .windowToolbar)
        }
        .navigationSubtitle(model.isTest ? "テスト版: 模擬サーバーに接続中" : "")
        .dropDestination(for: URL.self) { urls, _ in
            let folders = urls.filter { $0.hasDirectoryPath }
            model.add(folders)
            return !folders.isEmpty
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if let id = model.selection, model.runs[id]?.running != true { Task { await model.scan(id) } }
        }
        .sheet(isPresented: $model.showLogin) { LoginSheet() }
        .alert(item: $model.alert) { Alert(title: Text($0.title), message: Text($0.message)) }
    }
}

struct TestBanner: View {
    var body: some View {
        Text("テスト版: 模擬サーバーに接続中です。本物のパスワードを入力しないでください")
            .font(.callout.bold()).foregroundStyle(.black).padding(6).frame(maxWidth: .infinity).background(.orange)
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @State private var removing: AddonRecord?

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selected) {
            Section {
                if model.addons.isEmpty { Text("フォルダを追加してください").font(.callout).foregroundStyle(Color.esoMuted) }
                ForEach(model.addons) { addon in
                    row(addon).tag(SidebarItem.addon(addon.id)).contextMenu {
                        Button("Finder で表示") { NSWorkspace.shared.activateFileViewerSelecting([addon.folderURL]) }
                        Button("一覧から外す…") { removing = addon }.disabled(model.runs[addon.id]?.running == true)
                    }
                    .listRowBackground(rowBackground(.addon(addon.id)))
                }
            } header: { Text("アドオン").font(.eso(13)).foregroundStyle(Color.esoGold) }
            if model.account != nil, !model.creationsLoaded || model.creations.isEmpty || !model.unlinked.isEmpty { registered }
        }
        .scrollContentBackground(.hidden)
        .background { Backdrop() }
        .safeAreaInset(edge: .bottom, spacing: 0) { accountBar }
        .toolbar {
            ToolbarItem { Button { model.chooseFolders() } label: { Label("アドオンを追加", systemImage: "plus") }.help("アドオンを追加") }
        }
        .confirmationDialog("「\(removing.map(model.title(of:)) ?? "")」を一覧から外しますか？",
                            isPresented: .init(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("一覧から外す") { if let r = removing { model.remove(r.id) } }
        } message: { Text("ソースのフォルダ、Bethesda.net、GitHub の内容は変わりません。") }
    }

    private var registered: some View {
        Section {
            if model.loading && !model.creationsLoaded {
                HStack { ProgressView().controlSize(.small); Text("読み込んでいます…").foregroundStyle(Color.esoMuted) }.font(.callout)
            } else if !model.creationsLoaded {
                Button("もう一度読み込む") { Task { await model.loadCreations() } }
            } else if model.creations.isEmpty {
                Text("登録済みのアドオンはありません").font(.callout).foregroundStyle(Color.esoMuted)
            }
            ForEach(model.unlinked) { creation in
                VStack(alignment: .leading, spacing: 2) {
                    Text(creation.title).lineLimit(1)
                    Text(creation.summary).font(.caption).foregroundStyle(model.selected == .creation(creation.id) ? Color.esoBright : .esoMuted).lineLimit(1)
                }
                .padding(.vertical, 2).tag(SidebarItem.creation(creation.id))
                .listRowBackground(rowBackground(.creation(creation.id)))
            }
        } header: {
            VStack(alignment: .leading, spacing: 4) {
                Text("登録済み（フォルダ未設定）").font(.eso(13)).foregroundStyle(Color.esoGold).lineLimit(1).minimumScaleFactor(0.8)
                if model.matching { ProgressView().controlSize(.mini) }
                else if !model.unlinked.isEmpty {
                    Button("まとめて紐づける…") { model.chooseParentFolder() }.buttonStyle(.borderless).font(.callout).foregroundStyle(Color.esoText)
                        .help("親のフォルダから、名前が一致するソースを探します")
                }
            }
        }
    }

    @ViewBuilder private func rowBackground(_ item: SidebarItem) -> some View {
        if model.selected == item {
            RoundedRectangle(cornerRadius: 8)                       // lies exactly under the system's own highlight
                .fill(LinearGradient(colors: [.esoBronze.opacity(0.75), .esoBronze.opacity(0.1)], startPoint: .leading, endPoint: .trailing))
                .strokeBorder(Color.esoGold.opacity(0.6)).padding(.horizontal, 10)
        } else { Color.clear }
    }

    private func row(_ addon: AddonRecord) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title(of: addon)).lineLimit(1)
                Text(addon.version.isEmpty ? addon.folderURL.lastPathComponent : "\(addon.version) ・ \(addon.folderURL.lastPathComponent)")
                    .font(.caption).foregroundStyle(model.selection == addon.id ? Color.esoBright : .esoMuted).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let run = model.runs[addon.id] {
                if run.running { ProgressView().controlSize(.small) }
                else if run.error != nil { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.esoRed).help("失敗しました") }
                else { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.esoGreen).help("完了しました") }
            } else if let changes = model.scans[addon.id]?.git?.changes.count, changes > 0 {
                Text("\(changes)").font(.caption.monospacedDigit()).foregroundStyle(Color.esoMuted)
                    .padding(.horizontal, 6).padding(.vertical, 1).background(.quaternary, in: .capsule)
                    .help("コミットされていない変更: \(changes) 件")
            }
        }
        .padding(.vertical, 2)
    }

    private var accountBar: some View {
        VStack(spacing: 0) {
            Divide()
            HStack {
                if let account = model.account {
                    Image(systemName: "person.crop.circle.badge.checkmark").foregroundStyle(.tint)
                    Text(account).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Menu {
                        Button("アドオン一覧を更新") { Task { await model.loadCreations() } }
                        Button("サインアウト") { Task { await model.logout() } }.disabled(model.isBusy)
                    } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                } else {
                    Button { model.showLogin = true } label: {
                        Label("Bethesda.net にサインイン", systemImage: "person.crop.circle").frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(10)
        }
        .background { BarBackground() }
    }
}

struct LoginSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var username = UserDefaults.standard.string(forKey: "username") ?? ""
    @State private var password = ""
    @State private var remember = false
    @State private var error: String?
    @State private var working = false

    var body: some View {
        EsoSheet(title: "Bethesda.net にサインイン", width: 480) {
            if model.isTest { TestBanner() }
            else { Text("公式の ESO Add-On Uploader と同じアカウントを使います。").foregroundStyle(Color.esoMuted) }
            EsoSection {
                LabeledContent("ユーザー名またはメール") { EsoTextField(label: "ユーザー名またはメール", text: $username, width: 230).textContentType(.username) }
                LabeledContent("パスワード") { EsoTextField(label: "パスワード", text: $password, width: 230, secure: true).textContentType(.password) }
                Toggle("パスワードをキーチェーンに保存し、期限切れのときに自動でサインインする", isOn: $remember)
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.esoRed).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("キャンセル", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("サインイン") {
                    working = true
                    Task { error = await model.login(username.trimmingCharacters(in: .whitespaces), password, remember: remember); working = false }
                }
                .keyboardShortcut(.defaultAction).buttonStyle(.gold)
                .disabled(working || username.isEmpty || password.isEmpty)
            }
        }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("gitName") private var name = ""
    @AppStorage("gitEmail") private var email = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            EsoSection("コミットに使う名前") {
                Text("リポジトリに設定がないときに使います。").font(.callout).foregroundStyle(Color.esoMuted)
                LabeledContent("名前") { EsoTextField(label: "名前", text: $name, width: 280) }
                LabeledContent("メールアドレス") { EsoTextField(label: "メールアドレス", text: $email, width: 280) }
            }
            EsoSection("GitHub") {
                LabeledContent("GitHub CLI のアカウント", value: model.githubAccount ?? "サインインしていません（gh auth login）")
            }
        }
        .padding(24).frame(width: 540).background { Backdrop() }
    }
}

extension Creation {
    var stateLabel: String {
        switch state {
        case .published: return "公開中"
        case .changed: return "公開中（未公開の変更あり: \(ContentStatus(status).label)）"
        case .draft: return ContentStatus(status) == .published ? "非公開" : "下書き（\(ContentStatus(status).label)）"
        }
    }
    var summary: String { category.isEmpty ? stateLabel : "\(category) ・ \(stateLabel)" }
}

/// The title on Bethesda.net, with a way to change it.
struct TitleRow: View {
    @Environment(AppModel.self) private var model
    let creation: Creation
    @State private var editing = false

    var body: some View {
        LabeledContent("公開名称") {
            HStack(spacing: 10) {
                Text(creation.title).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Button("変更…") { editing = true }.disabled(model.switching.contains(creation.id))
            }
        }
        .sheet(isPresented: $editing, onDismiss: model.showRenameNotice) { RenameSheet(creation: creation) }
    }
}

struct RenameSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// As it was when the sheet opened: the list may change while the new title is on its way.
    @State private var creation: Creation
    @State private var title: String
    @State private var publish: Bool
    @State private var working = false
    @State private var error: String?

    init(creation: Creation) {
        _creation = State(initialValue: creation)
        _title = State(initialValue: creation.title)
        _publish = State(initialValue: creation.state == .published)
    }

    private var trimmed: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var tooLong: Bool { trimmed.utf16.count > TitleChange.limit }

    var body: some View {
        EsoSheet(title: "公開名称を変更", width: 540) {
            EsoSection {
                LabeledContent("今の名称") { Text(creation.title).multilineTextAlignment(.trailing).textSelection(.enabled) }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("新しい名称")
                        Spacer()
                        Text("\(trimmed.utf16.count) / \(TitleChange.limit)").font(.caption.monospacedDigit()).foregroundStyle(tooLong ? Color.esoRed : .esoMuted)
                    }
                    EsoTextField(label: "新しい名称", text: $title)
                }
                if creation.isPublic {
                    Toggle(isOn: $publish) {
                        Text("すぐに公開する")
                        Text(creation.state == .changed
                             ? "まだ公開していないリリースや変更も、一緒に公開されます。"
                             : "オフにすると下書きに保存し、次に公開するときに変わります。")
                            .font(.callout).foregroundStyle(Color.esoMuted)
                    }
                }
            }
            .disabled(working)
            Text(creation.isPublic ? "ソースの .addon ファイルに書かれた名前は変わりません。"
                                   : "このアドオンは非公開のままです。ソースの .addon ファイルに書かれた名前は変わりません。")
                .font(.callout).foregroundStyle(Color.esoMuted).fixedSize(horizontal: false, vertical: true)
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.esoRed).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if working {
                    ProgressView()
                    Text(publish && creation.isPublic ? "変更して、公開されるのを待っています…" : "変更しています…").font(.callout).foregroundStyle(Color.esoMuted)
                }
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                Button(publish && creation.isPublic ? "変更して公開" : "変更") {
                    working = true; error = nil
                    Task {
                        error = await model.rename(creation, to: trimmed, publish: publish && creation.isPublic)
                        working = false
                        if error == nil { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction).buttonStyle(.gold)
                .disabled(working || trimmed.isEmpty || tooLong || trimmed == creation.title)
            }
        }
        .interactiveDismissDisabled(working)
    }
}

/// Shows whether an add-on is public, and takes it out of public view.
struct VisibilityRow: View {
    @Environment(AppModel.self) private var model
    let creation: Creation
    var offersPublish = false
    @State private var asking = false
    @State private var publish = false

    private func ask(publish: Bool) { self.publish = publish; asking = true }

    var body: some View {
        LabeledContent("状態") {
            HStack(spacing: 10) {
                Text(creation.stateLabel)
                if model.switching.contains(creation.id) {
                    ProgressView().controlSize(.small)
                } else {
                    if offersPublish && creation.canPublish { Button("公開する…") { ask(publish: true) } }
                    if creation.isPublic {
                        Button("非公開に戻す…") { ask(publish: false) }.disabled(!creation.canUnpublish)
                            .help(creation.canUnpublish ? "Bethesda.net での公開を取り消します" : "公開待ちのリリースがある間は取り消せません（公式ツールと同じ条件です）")
                    }
                }
            }
        }
        .confirmationDialog(publish ? "「\(creation.title)」を公開しますか？" : "「\(creation.title)」を非公開に戻しますか？", isPresented: $asking) {
            if publish { Button("公開する") { Task { await model.publish(creation) } } }
            else { Button("非公開に戻す", role: .destructive) { Task { await model.unpublish(creation) } } }
        } message: {
            Text(publish ? "すぐに Bethesda.net で誰でも見られるようになります。"
                 : "ほかの人は見ることもダウンロードすることもできなくなります。Bethesda.net からは削除されません。もう一度使えるようにするには、公開し直す必要があります。\n次のアップロードで自動的に公開されないよう、自動公開もオフにします。")
        }
    }
}

/// An add-on that is on Bethesda.net but has no source folder here yet.
struct CreationDetail: View {
    @Environment(AppModel.self) private var model
    let creation: Creation

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
            Banner(title: creation.title, subtitle: creation.summary) {}
            EsoSection("Bethesda.net") {
                TitleRow(creation: creation)
                LabeledContent("カテゴリー", value: creation.category.isEmpty ? "-" : creation.category)
                VisibilityRow(creation: creation, offersPublish: true)
                if let latest = model.releases[creation.id]?.latestPublished {
                    LabeledContent(creation.isPublic ? "公開中の最新バージョン" : "以前公開したバージョン", value: latest.version)
                }
                LabeledContent("ページ") { Link("Bethesda.net で開く", destination: creation.webURL) }
            }
            EsoSection("ソース") {
                LabeledContent("ソースのフォルダ") {
                    Button("フォルダを選ぶ…") { model.chooseFolder(for: creation) }.buttonStyle(.gold)
                }
                Text("フォルダを選ぶと、新しいバージョンをアップロードできるようになります。").font(.callout).foregroundStyle(Color.esoMuted)
            }
            }
            .padding(.horizontal, 26).padding(.top, 8).padding(.bottom, 24)
        }
        .belowTitle()
        .navigationTitle(creation.title)
        .task { if model.releases[creation.id] == nil { await model.loadReleases(creation.id) } }
    }
}
