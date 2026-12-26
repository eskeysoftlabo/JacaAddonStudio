import AppKit
import SwiftUI

// The look of the app: night blue, parchment and old gold, after icon.png. Ornaments are drawn here;
// nothing comes from the game itself.

extension Color {
    static let esoNight = Color(.sRGB, red: 0.035, green: 0.045, blue: 0.075)
    static let esoPanel = Color(.sRGB, red: 0.075, green: 0.085, blue: 0.125)
    static let esoInset = Color(.sRGB, red: 0.025, green: 0.03, blue: 0.05)
    static let esoText = Color(.sRGB, red: 0.80, green: 0.78, blue: 0.66)
    static let esoBright = Color(.sRGB, red: 0.96, green: 0.94, blue: 0.85)
    static let esoMuted = Color(.sRGB, red: 0.61, green: 0.59, blue: 0.49)
    static let esoFaint = Color(.sRGB, red: 0.45, green: 0.44, blue: 0.38)
    static let esoGold = Color(.sRGB, red: 0.90, green: 0.75, blue: 0.44)
    static let esoBronze = Color(.sRGB, red: 0.52, green: 0.41, blue: 0.23)
    static let esoGreen = Color(.sRGB, red: 0.45, green: 0.79, blue: 0.36)
    static let esoBlue = Color(.sRGB, red: 0.42, green: 0.66, blue: 1.00)
    static let esoAmber = Color(.sRGB, red: 0.96, green: 0.65, blue: 0.25)
    static let esoRed = Color(.sRGB, red: 1.00, green: 0.45, blue: 0.38)
}

extension Font {
    /// The lettering of the ribbon in icon.png, with Mincho for Japanese. Its figures are full height, so versions stay readable.
    static func eso(_ size: CGFloat) -> Font {
        let mincho = NSFontDescriptor(name: "HiraMinProN-W6", size: size)
        let descriptor = NSFontDescriptor(name: "Cochin-Bold", size: size).addingAttributes([.cascadeList: [mincho]])
        return Font((NSFont(descriptor: descriptor, size: size) ?? .boldSystemFont(ofSize: size)) as CTFont)
    }
}

// MARK: Shapes

/// A rectangle with its corners cut off.
struct CutRectangle: InsettableShape {
    var cut: CGFloat = 7
    var inset: CGFloat = 0
    func inset(by amount: CGFloat) -> CutRectangle { CutRectangle(cut: cut, inset: inset + amount) }
    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset), c = min(cut, r.width / 2, r.height / 2)
        return Path { p in
            p.addLines([.init(x: r.minX + c, y: r.minY), .init(x: r.maxX - c, y: r.minY), .init(x: r.maxX, y: r.minY + c),
                        .init(x: r.maxX, y: r.maxY - c), .init(x: r.maxX - c, y: r.maxY), .init(x: r.minX + c, y: r.maxY),
                        .init(x: r.minX, y: r.maxY - c), .init(x: r.minX, y: r.minY + c)])
            p.closeSubpath()
        }
    }
}

struct Diamond: InsettableShape {
    var inset: CGFloat = 0
    func inset(by amount: CGFloat) -> Diamond { Diamond(inset: inset + amount) }
    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        return Path { p in
            p.addLines([.init(x: r.midX, y: r.minY), .init(x: r.maxX, y: r.midY), .init(x: r.midX, y: r.maxY), .init(x: r.minX, y: r.midY)])
            p.closeSubpath()
        }
    }
}

/// Thin brackets with a small diamond in the four corners, like the frame in icon.png.
private struct CornerOrnaments: View {
    var length: CGFloat = 34
    var body: some View {
        Canvas { context, size in
            for (x, y) in [(0.0, 0.0), (1, 0), (0, 1), (1, 1)] {
                var c = context
                c.translateBy(x: x * size.width, y: y * size.height)
                c.scaleBy(x: x == 0 ? 1 : -1, y: y == 0 ? 1 : -1)
                let bracket = Path { p in
                    p.move(to: .init(x: 5, y: length)); p.addLine(to: .init(x: 5, y: 13)); p.addLine(to: .init(x: 13, y: 5)); p.addLine(to: .init(x: length, y: 5))
                }
                c.stroke(bracket, with: .linearGradient(.init(colors: [.esoGold, .esoGold.opacity(0)]), startPoint: .init(x: 9, y: 9), endPoint: .init(x: length * 0.75, y: length * 0.75)), lineWidth: 1)
                c.fill(Diamond().path(in: .init(x: 3, y: 3, width: 7, height: 7)), with: .color(.esoGold))
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// A gold line that fades out at both ends around a diamond.
struct Divide: View {
    var body: some View {
        HStack(spacing: 8) {
            line(.leading)
            Diamond().strokeBorder(Color.esoGold, lineWidth: 1).frame(width: 7, height: 11)
            line(.trailing)
        }
        .frame(height: 11).accessibilityHidden(true)
    }
    private func line(_ edge: UnitPoint) -> some View {
        LinearGradient(colors: [.clear, .esoBronze], startPoint: edge, endPoint: edge == .leading ? .trailing : .leading).frame(height: 1)
    }
}

/// Behind the bars at the bottom: hides what scrolls under them, softly at the top.
struct BarBackground: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.esoNight.opacity(0), .esoNight], startPoint: .top, endPoint: .bottom).frame(height: 18)
            Color.esoNight
        }
        .padding(.top, -14).ignoresSafeArea()
    }
}

/// The night sky behind everything.
struct Backdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(.sRGB, red: 0.075, green: 0.095, blue: 0.16), .esoNight], startPoint: .top, endPoint: .bottom)
            Canvas { context, size in                                   // a little grain, the same on every redraw
                var seed: UInt64 = 0x9E3779B97F4A7C15
                func next() -> Double { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return Double(seed % 10_000) / 10_000 }
                for _ in 0..<Int(size.width * size.height / 260) {
                    let dot = CGRect(x: next() * size.width, y: next() * size.height, width: 1, height: 1)
                    context.fill(Path(dot), with: .color(.white.opacity(next() * 0.07)))
                }
            }
            .drawingGroup()
        }
        .ignoresSafeArea().accessibilityHidden(true)
    }
}

// MARK: Containers

struct EsoSection<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let title {
                HStack(spacing: 9) {
                    Diamond().fill(Color.esoGold).frame(width: 7, height: 11).accessibilityHidden(true)
                    Text(title).font(.eso(17)).foregroundStyle(Color.esoGold).accessibilityAddTraits(.isHeader)
                    LinearGradient(colors: [.esoBronze, .clear], startPoint: .leading, endPoint: .trailing).frame(height: 1)
                }
            }
            VStack(alignment: .leading, spacing: 13) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18).padding(.vertical, 15)
                .background { CutRectangle().fill(Color.esoPanel.opacity(0.85)) }
                .overlay { CutRectangle().strokeBorder(Color.esoBronze.opacity(0.55)).allowsHitTesting(false) }
        }
    }
}

/// The title plate of a page.
struct Banner<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var trailing: Trailing

    private static var castle: NSImage? { Bundle.main.image(forResource: "Castle") }

    var body: some View {
        HStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 70, height: 70).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.eso(27)).lineLimit(2).minimumScaleFactor(0.7)
                    .foregroundStyle(LinearGradient(colors: [Color(.sRGB, red: 1, green: 0.93, blue: 0.74), .esoGold], startPoint: .top, endPoint: .bottom))
                    .shadow(color: .black.opacity(0.8), radius: 2, y: 1)
                Text(subtitle).font(.callout).foregroundStyle(Color.esoText)
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, 24).padding(.vertical, 18)
        .frame(minHeight: 116)
        .background {
            LinearGradient(colors: [Color(.sRGB, red: 0.05, green: 0.07, blue: 0.13), Color(.sRGB, red: 0.13, green: 0.17, blue: 0.28)], startPoint: .leading, endPoint: .trailing)
            .overlay(alignment: .trailing) {
                if let castle = Self.castle {
                    Image(nsImage: castle).resizable().scaledToFill().frame(width: 250).frame(maxHeight: .infinity)
                        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.85), location: 0.45)], startPoint: .leading, endPoint: .trailing))
                }
            }
            .clipShape(CutRectangle(cut: 9)).accessibilityHidden(true)
        }
        .overlay { CutRectangle(cut: 9).strokeBorder(Color.esoBronze).allowsHitTesting(false) }
        .overlay { CornerOrnaments().padding(3) }
    }
}

/// A sheet in the style of the app.
struct EsoSheet<Content: View>: View {
    let title: String
    let width: CGFloat
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            VStack(spacing: 8) {
                Text(title).font(.eso(21)).foregroundStyle(Color.esoGold).accessibilityAddTraits(.isHeader)
                Divide()
            }
            .frame(maxWidth: .infinity)
            content
        }
        .padding(26).frame(width: width)
        .background { Backdrop() }
        .overlay { CornerOrnaments(length: 48).padding(6) }
        .esoStyle()
    }
}

// MARK: Controls

extension View {
    /// Text colours and control styles for a page or sheet. The sidebar and toolbar keep the system's controls.
    func esoStyle() -> some View {
        foregroundStyle(Color.esoText).tint(.esoGold)
            .buttonStyle(.eso).toggleStyle(.eso).labeledContentStyle(.eso).disclosureGroupStyle(.eso).progressViewStyle(.eso)
    }

    /// Keeps a page from scrolling under the window's title: a view that touches the safe area extends into it.
    func belowTitle() -> some View { padding(.top, 1) }

    /// A sunken field. The focused one lights up.
    func esoField(width: CGFloat? = nil, focused: Bool = false) -> some View {
        textFieldStyle(.plain).foregroundStyle(Color.esoBright)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: width)
            .background { CutRectangle(cut: 4).fill(Color.esoInset) }
            .overlay { CutRectangle(cut: 4).strokeBorder(focused ? Color.esoGold : .esoBronze.opacity(0.7)).allowsHitTesting(false) }
    }
}

/// A one-line text field that knows whether it is being typed in.
struct EsoTextField: View {
    let label: String
    @Binding var text: String
    var prompt = ""
    var width: CGFloat?
    var secure = false
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if secure { SecureField(label, text: $text, prompt: Text(prompt)) } else { TextField(label, text: $text, prompt: Text(prompt).foregroundStyle(Color.esoFaint)) }
        }
        .labelsHidden().focused($focused).esoField(width: width, focused: focused)
    }
}

/// A pull-down that shows the current choice.
struct EsoPicker<Value: Hashable, Options: View>: View {
    let label: String
    let current: String
    @Binding var selection: Value
    @ViewBuilder var options: Options

    var body: some View {
        LabeledContent(label) {
            Menu {
                Picker(label, selection: $selection) { options }.pickerStyle(.inline).labelsHidden()
            } label: {
                HStack(spacing: 8) {
                    Text(current).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2.bold()).foregroundStyle(Color.esoGold)
                }
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.eso).fixedSize()
            .accessibilityLabel(label).accessibilityValue(current)
        }
    }
}

private struct EsoButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let primary: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var size
    @State private var hovering = false

    private var fill: AnyShapeStyle {
        guard isEnabled else { return AnyShapeStyle(Color.esoPanel) }
        if primary {
            return AnyShapeStyle(LinearGradient(colors: [Color(.sRGB, red: 0.97, green: 0.86, blue: 0.58), Color(.sRGB, red: 0.74, green: 0.55, blue: 0.25)], startPoint: .top, endPoint: .bottom))
        }
        return AnyShapeStyle(LinearGradient(colors: [Color(.sRGB, red: 0.17, green: 0.18, blue: 0.23), Color(.sRGB, red: 0.09, green: 0.10, blue: 0.14)], startPoint: .top, endPoint: .bottom))
    }
    private var text: Color {
        if !isEnabled { return .esoMuted }
        if primary { return Color(.sRGB, red: 0.10, green: 0.08, blue: 0.04) }
        return configuration.role == .destructive ? .esoRed : hovering ? .esoBright : .esoGold
    }

    var body: some View {
        let shape = CutRectangle(cut: size == .large ? 7 : 5)
        configuration.label
            .fontWeight(primary ? .bold : .medium).foregroundStyle(text)
            .padding(.horizontal, size == .large ? 18 : 12).padding(.vertical, size == .large ? 9 : 5)
            .background { shape.fill(fill) }
            .overlay { shape.strokeBorder(isEnabled ? (hovering || primary ? Color.esoGold : .esoBronze) : .esoBronze.opacity(0.4)) }
            .shadow(color: .esoGold.opacity(isEnabled && hovering ? 0.35 : 0), radius: 7)
            .brightness(configuration.isPressed ? -0.12 : 0)
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}

struct EsoButtonStyle: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View { EsoButtonBody(configuration: configuration, primary: primary) }
}

extension ButtonStyle where Self == EsoButtonStyle {
    static var eso: EsoButtonStyle { EsoButtonStyle() }
    /// The one button that matters most.
    static var gold: EsoButtonStyle { EsoButtonStyle(primary: true) }
}

/// A switch whose knob is a diamond.
struct EsoToggleStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        Button { withAnimation(.snappy(duration: 0.15)) { configuration.isOn.toggle() } } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) { configuration.label }.multilineTextAlignment(.leading)
                Spacer(minLength: 12)
                Text(configuration.isOn ? "オン" : "オフ").font(.callout).foregroundStyle(configuration.isOn ? Color.esoGold : .esoMuted)
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    CutRectangle(cut: 5).fill(configuration.isOn ? Color.esoBronze.opacity(0.55) : .esoInset)
                    CutRectangle(cut: 5).strokeBorder(configuration.isOn ? Color.esoGold : .esoBronze.opacity(0.7))
                    Diamond().fill(configuration.isOn ? Color.esoGold : .esoFaint).frame(width: 14, height: 16).padding(.horizontal, 4)
                }
                .frame(width: 44, height: 20)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).opacity(isEnabled ? 1 : 0.5)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
    }
}

struct EsoCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 9) {
                ZStack {
                    CutRectangle(cut: 3).fill(Color.esoInset)
                    CutRectangle(cut: 3).strokeBorder(configuration.isOn ? Color.esoGold : .esoBronze)
                    if configuration.isOn { Image(systemName: "checkmark").font(.system(size: 9, weight: .black)).foregroundStyle(Color.esoGold) }
                }
                .frame(width: 16, height: 16)
                configuration.label
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox) }
    }
}

extension ToggleStyle where Self == EsoToggleStyle { static var eso: EsoToggleStyle { .init() } }
extension ToggleStyle where Self == EsoCheckboxStyle { static var esoCheckbox: EsoCheckboxStyle { .init() } }

struct EsoLabeledContentStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 14) {
            configuration.label
            Spacer(minLength: 0)
            configuration.content.foregroundStyle(Color.esoBright)
        }
    }
}
extension LabeledContentStyle where Self == EsoLabeledContentStyle { static var eso: EsoLabeledContentStyle { .init() } }

struct EsoDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Button { withAnimation(.snappy(duration: 0.18)) { configuration.isExpanded.toggle() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrowtriangle.right.fill").font(.system(size: 8)).foregroundStyle(Color.esoGold)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                    configuration.label
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? "開いています" : "閉じています")
            if configuration.isExpanded {
                VStack(alignment: .leading, spacing: 8) { configuration.content }.padding(.leading, 18)
            }
        }
    }
}
extension DisclosureGroupStyle where Self == EsoDisclosureStyle { static var eso: EsoDisclosureStyle { .init() } }

/// A bar like an experience bar when the amount is known, a turning diamond when it is not.
struct EsoProgressStyle: ProgressViewStyle {
    @Environment(\.accessibilityReduceMotion) private var still
    func makeBody(configuration: Configuration) -> some View {
        if let value = configuration.fractionCompleted {
            GeometryReader { box in
                ZStack(alignment: .leading) {
                    CutRectangle(cut: 4).fill(Color.esoInset)
                    LinearGradient(colors: [.esoBronze, .esoGold], startPoint: .leading, endPoint: .trailing)
                        .frame(width: box.size.width * value).clipShape(CutRectangle(cut: 4))
                    CutRectangle(cut: 4).strokeBorder(Color.esoBronze)
                }
            }
            .frame(height: 10)
        } else {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { time in
                let turn = time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
                Diamond().strokeBorder(Color.esoGold, lineWidth: 1.5).frame(width: 9, height: 14)
                    .rotation3DEffect(.degrees(still ? 0 : turn * 360), axis: (0, 1, 0))
            }
            .frame(width: 14, height: 14)
        }
    }
}
extension ProgressViewStyle where Self == EsoProgressStyle { static var eso: EsoProgressStyle { .init() } }
