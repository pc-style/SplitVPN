import AppKit
import SwiftUI

// Values come from the Paper file "splitvpn".
enum C {
    static let ground = Color(hex: 0x050505)
    static let surface = Color(hex: 0x101010)
    static let raised = Color(hex: 0x232323)
    static let border = Color(hex: 0x232323)
    static let borderStrong = Color(hex: 0x3A3A3A)
    static let rowLine = Color(hex: 0x1A1A1A)
    static let text = Color(hex: 0xF4F4F4)
    static let textSoft = Color(hex: 0xE2E2E2)
    static let muted = Color(hex: 0x888888)
    static let checkOff = Color(hex: 0x4A4A4A)
    static let accent = Color(hex: 0xDCED9F)
    static let accentDim = Color(hex: 0x5D6545)
    static let onAccent = Color(hex: 0x35451C)
    static let trackOff = Color(hex: 0x2A2A2A)
    static let error = Color(hex: 0xFF9B90)
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

enum F {
    static func registerFonts() {
        if let url = Bundle.main.url(forResource: "JetBrainsMono-Regular", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
    static let title = Font.system(size: 16, weight: .medium)
    static let body = Font.system(size: 14)
    static let bodyMedium = Font.system(size: 14, weight: .medium)
    static let caption = Font.system(size: 13)
    static let mono = Font.custom("JetBrains Mono", size: 13)
}

/// Bordered surface used for cards, lists and inputs.
struct Surface: ViewModifier {
    var radius: CGFloat
    var fill: Color = C.surface
    var stroke: Color = C.border

    func body(content: Content) -> some View {
        content
            .background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(stroke, lineWidth: 1))
    }
}

extension View {
    func surface(_ radius: CGFloat, fill: Color = C.surface, stroke: Color = C.border) -> some View {
        modifier(Surface(radius: radius, fill: fill, stroke: stroke))
    }
}

/// Floating menu panel (Add app, Country picker).
struct MenuPanel: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(6)
            .background(C.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
            .shadow(color: .black.opacity(0.25), radius: 12, y: 8)
            .shadow(color: .black.opacity(0.19), radius: 24, y: 24)
    }
}

// MARK: Buttons

struct SecondaryButton: ButtonStyle {
    var fill: Color = C.surface
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(F.body)
            .foregroundStyle(C.textSoft)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .surface(8, fill: configuration.isPressed ? C.raised : fill)
            .contentShape(Rectangle())
    }
}

struct PrimaryButton: ButtonStyle {
    var height: CGFloat = 32
    var radius: CGFloat = 8
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(F.bodyMedium)
            .foregroundStyle(C.onAccent)
            .padding(.horizontal, height > 32 ? 16 : 12)
            .frame(height: height)
            .background(C.accent.opacity(configuration.isPressed ? 0.85 : 1),
                        in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(alignment: .top) {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.4), .clear], startPoint: .top, endPoint: .center), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.4), radius: 1, y: 1)
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Rectangle())
    }
}

// MARK: Switch

enum SwitchState { case off, busy, on }

struct SoftSwitch: View {
    var state: SwitchState
    var action: () -> Void

    var body: some View {
        let isRight = state != .off
        Button(action: action) {
            ZStack(alignment: isRight ? .trailing : .leading) {
                Capsule()
                    .fill(state == .on ? C.accent : state == .busy ? C.accentDim : C.trackOff)
                    .overlay(Capsule().stroke(Color.black.opacity(0.35), lineWidth: 1).blur(radius: 1).offset(y: 1).mask(Capsule()))
                Circle()
                    .fill(LinearGradient(colors: [.white, Color(hex: 0xE6E6E6)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 22, height: 22)
                    .shadow(color: .black.opacity(0.35), radius: 1, y: 1)
                    .overlay {
                        if state == .busy { Spinner().frame(width: 12, height: 12) }
                    }
                    .padding(2)
            }
            .frame(width: 44, height: 26)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: state)
        }
        .buttonStyle(.plain)
    }
}

struct Spinner: View {
    var body: some View {
        TimelineView(.animation) { context in
            let angle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9 * 360
            ZStack {
                Circle().stroke(Color(hex: 0xD0D0D0), lineWidth: 1.5)
                Circle().trim(from: 0, to: 0.25)
                    .stroke(Color(hex: 0x505050), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(angle - 90))
            }
            .padding(1)
        }
    }
}

// MARK: Checkbox

struct Checkbox: View {
    var checked: Bool
    var body: some View {
        ZStack {
            if checked {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(C.textSoft)
                CheckShape().stroke(C.ground, style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                    .frame(width: 10, height: 8)
            } else {
                RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(C.checkOff, lineWidth: 1.5)
            }
        }
        .frame(width: 18, height: 18)
    }
}

/// The check path from the design: M1 4 l2.6 2.6 L9 1 in a 10x8 box.
struct CheckShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let sx = r.width / 10, sy = r.height / 8
        p.move(to: CGPoint(x: r.minX + 1 * sx, y: r.minY + 4 * sy))
        p.addLine(to: CGPoint(x: r.minX + 3.6 * sx, y: r.minY + 6.6 * sy))
        p.addLine(to: CGPoint(x: r.minX + 9 * sx, y: r.minY + 1 * sy))
        return p
    }
}

// MARK: Search field

struct SearchField: View {
    var placeholder: String
    @Binding var text: String
    var height: CGFloat = 40
    var fill: Color = C.surface
    var focus: FocusState<Bool>.Binding? = nil

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(C.muted)
            field
        }
        .padding(.horizontal, 12)
        .frame(height: height)
        .surface(8, fill: fill)
    }

    @ViewBuilder private var field: some View {
        let tf = TextField("", text: $text, prompt: Text(placeholder).foregroundColor(C.muted))
            .textFieldStyle(.plain)
            .font(F.body)
            .foregroundStyle(C.text)
        if let focus { tf.focused(focus) } else { tf }
    }
}

/// Plain hover tracking without the @State macro, which the Command Line Tools toolchain lacks.
struct HoverRow<Content: View>: View {
    private let hovering = State(initialValue: false)
    var highlight: Color = C.raised
    var forceHighlight = false
    var radius: CGFloat = 8
    @ViewBuilder var content: (Bool) -> Content

    var body: some View {
        let on = hovering.wrappedValue || forceHighlight
        content(on)
            .background(forceHighlight ? C.raised : on ? highlight : .clear,
                        in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hovering.wrappedValue = $0 }
    }
}

#if SNAPSHOT
extension F {
    static func registerFontsFrom(path: String) {
        CTFontManagerRegisterFontsForURL(URL(fileURLWithPath: path) as CFURL, .process, nil)
    }
}
#endif
