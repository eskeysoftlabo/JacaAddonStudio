import SwiftUI

@main
struct JacaAddonStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("JACA Addon Studio", id: "main") {
            ContentView()
                .environment(model)
                .tint(.jacaGold)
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
        Settings { SettingsView().environment(model) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?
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

extension Color {
    static let jacaGold = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.87, green: 0.70, blue: 0.38, alpha: 1)
            : NSColor(srgbRed: 0.60, green: 0.43, blue: 0.11, alpha: 1)
    })
    static let jacaNavy = Color(.sRGB, red: 0.07, green: 0.10, blue: 0.20)
    static let jacaPaleGold = Color(.sRGB, red: 0.93, green: 0.79, blue: 0.50)
}

/// Like .borderedProminent, but still visible while disabled: the system style fades into a white sheet.
struct GoldButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var size

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.semibold)
            .foregroundStyle(isEnabled ? Color.jacaNavy : .secondary)
            .padding(.horizontal, size == .large ? 16 : 12).padding(.vertical, size == .large ? 8 : 4)
            .background(isEnabled ? AnyShapeStyle(Color.jacaPaleGold) : AnyShapeStyle(.quaternary), in: .capsule)
            .overlay { Capsule().strokeBorder(isEnabled ? Color.jacaGold.opacity(0.7) : .clear) }
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(.capsule)
    }
}

extension ButtonStyle where Self == GoldButtonStyle {
    static var gold: GoldButtonStyle { GoldButtonStyle() }
}
