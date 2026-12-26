import SwiftUI

@main
struct JacaAddonStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("JACA Addon Studio", id: "main") {
            ContentView()
                .environment(model)
                .tint(.esoGold).foregroundStyle(Color.esoText)
                .frame(minWidth: 860, minHeight: 560)
                .task { delegate.model = model; await model.start() }
        }
        .defaultSize(width: 1040, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("アドオンを追加…") { model.chooseFolders() }.keyboardShortcut("n")
            }
            CommandGroup(after: .newItem) {
                Button("再読み込み") {
                    Task {
                        if let id = model.selection { await model.scan(id) }
                        if model.account != nil { await model.loadCreations() }
                    }
                }.keyboardShortcut("r")
            }
        }
        Settings { SettingsView().environment(model).esoStyle() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?
    /// The skin is a night one, whatever the system uses; this covers alerts and panels as well.
    func applicationWillFinishLaunching(_ notification: Notification) { NSApp.appearance = NSAppearance(named: .darkAqua) }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.isBusy else { model?.save(); return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "アップロードの途中です"
        alert.informativeText = "いま終了すると、Bethesda.net に未完成のリリースが残ることがあります。"
        alert.addButton(withTitle: "続ける")
        alert.addButton(withTitle: "終了する")
        if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        model.save()
        return .terminateNow
    }
}
