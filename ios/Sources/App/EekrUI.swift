import SwiftUI
import CoreText
import UIKit

struct EekrPalette {
    let background: Color
    let surface: Color
    let raised: Color
    let border: Color
    let accent: Color
    let onAccent: Color
    let motion: Bool
    let text: Color
    let muted: Color
    let success: Color
    let warning: Color
    let error: Color
    let radius: CGFloat
    let control: CGFloat
    let spacing: CGFloat
    let inset: CGFloat
    let opacity: Double
    let animation: Double
    let glass: Bool

    private static let tokens: [String: Any] = {
        guard let url = Bundle.main.url(forResource: "eekr", withExtension: "json"),
              let data = try? Data(contentsOf: url), let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return parsed
    }()

    private static let themes = tokens["themes"] as? [String: [String: String]] ?? [:]
    static let names = ["System", "eekr Dark", "eekr AMOLED", "eekr Light", "eekr Glass"]
        + (tokens["themeOrder"] as? [String] ?? [])

    static func usesLightAppearance(_ name: String) -> Bool {
        name == "eekr Light" || themes[name]?["appearance"] == "light"
    }

    init(_ preferences: Preferences = Preferences(), light: Bool = false, dashboard: Bool = false) {
        let preset = Self.themes[preferences.theme] ?? [:]
        let defaults = Self.tokens[(light || Self.usesLightAppearance(preferences.theme)) ? "light" : "dark"] as? [String: String] ?? [:]
        let source = defaults.merging(preset) { _, value in value }
        let size = Self.tokens["geometry"] as? [String: Double] ?? [:]
        func color(_ name: String, _ fallback: String) -> Color { Color(eekrHex: source[name] ?? fallback) }
        background = preferences.theme == "eekr AMOLED" ? .black : color("background", "17181C")
        surface = color("surface", "22242A")
        raised = color("raised", "2F323A")
        border = color("border", "484C56")
        accent = preferences.accent.isEmpty ? color("accent", "FF8886") : Color(eekrHex: preferences.accent)
        let hex = preferences.accent.isEmpty ? (source["accent"] ?? "FF8886") : preferences.accent
        let rgb = UInt32(hex, radix: 16) ?? 0xFF8886
        func channel(_ shift: UInt32) -> Double {
            let v = Double((rgb >> shift) & 255) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
        onAccent = luminance > 0.179 ? .black : .white
        motion = preferences.motion
        text = color("text", "F4F4F6")
        muted = color("muted", "BCC0C9")
        success = color("success", "B4CE96")
        warning = color("warning", "F4B091")
        error = color("error", "FF8886")
        radius = size["card"] ?? 16
        control = size["control"] ?? 11
        let density = dashboard ? preferences.dashboardDensity : nil
        let compact = density == "compact" || ((density == nil || density == "system") && preferences.compact)
        spacing = density == "expanded" ? 18 : compact ? 8 : size["spacing"] ?? 12
        inset = density == "expanded" ? 22 : compact ? 12 : size["inset"] ?? 18
        opacity = preferences.opacity
        animation = (size["animationMs"] ?? 180) / 1000
        glass = preferences.theme == "eekr Glass"
    }
}

extension Color {
    init(eekrHex hex: String) {
        let value = UInt32(hex, radix: 16) ?? 0xFF8886
        self.init(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
}
private struct EekrKey: EnvironmentKey { static let defaultValue = EekrPalette() }
extension EnvironmentValues {
    var eekr: EekrPalette {
        get { self[EekrKey.self] }
        set { self[EekrKey.self] = newValue }
    }
}

enum EekrType {
    private static let fonts: Void = {
        for name in ["Unbounded", "Inter", "JetBrainsMono"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "ttf") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }()
    static func brand(_ size: CGFloat, _ relative: Font.TextStyle = .headline) -> Font {
        _ = fonts
        return .custom("Unbounded-Regular", size: size, relativeTo: relative)
    }
    static func body(_ size: CGFloat = 15, _ relative: Font.TextStyle = .body) -> Font {
        _ = fonts
        return .custom("Inter-Regular", size: size, relativeTo: relative)
    }
    static func mono(_ size: CGFloat = 13) -> Font {
        _ = fonts
        return .custom("JetBrainsMono-Regular", size: size, relativeTo: .caption)
    }
}
struct EekrCard<Content: View>: View {
    @Environment(\.eekr) private var palette
    @Environment(\.accessibilityReduceTransparency) private var reduced
    var glass: Bool
    let content: Content
    init(glass: Bool = false, @ViewBuilder content: () -> Content) {
        self.glass = glass
        self.content = content()
    }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: palette.radius, style: .continuous)
        VStack(alignment: .leading, spacing: 8) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(palette.spacing + 2)
            .background {
                if palette.glass && !reduced { shape.fill(.ultraThinMaterial) }
                shape.fill(LinearGradient(colors: [glass ? palette.raised : palette.surface, palette.surface],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                    .opacity(reduced ? 1 : palette.opacity * (palette.glass ? 0.74 : 1))
            }
            .overlay { shape.strokeBorder(palette.border) }
            .background {
                if #available(iOS 26.0, *), glass && palette.glass && !reduced {
                    shape.fill(.clear).glassEffect(.regular, in: shape)
                }
            }
    }
}

struct EekrButtonStyle: ButtonStyle {
    @Environment(\.eekr) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.isEnabled) private var enabled
    var emphasized = false
    var destructive = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(EekrType.body(14))
            .foregroundStyle(destructive ? palette.error : emphasized ? palette.onAccent : palette.text)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(destructive ? palette.error.opacity(0.08) : emphasized ? palette.accent : palette.raised, in: .rect(cornerRadius: palette.control))
            .overlay {
                RoundedRectangle(cornerRadius: palette.control)
                    .strokeBorder(destructive ? palette.error.opacity(0.65) : emphasized ? Color.clear : palette.border)
            }
            .contentShape(.rect)
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.72 : 1)
            .scaleEffect(configuration.isPressed && !reduced && palette.motion ? 0.98 : 1)
            .animation(reduced || !palette.motion ? nil : .easeOut(duration: palette.animation), value: configuration.isPressed)
    }
}

struct EekrMenu<Content: View>: View {
    @Environment(\.eekr) private var palette
    @Environment(\.isEnabled) private var enabled
    let title: String
    let value: String?
    let content: Content

    init(_ title: String, value: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.value = value
        self.content = content()
    }

    var body: some View {
        Menu {
            content
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    if let value {
                        Text(title).font(EekrType.body(11, .caption)).foregroundStyle(palette.muted)
                        Text(value).font(EekrType.body(14)).foregroundStyle(palette.text)
                    } else {
                        Text(title).font(EekrType.body(14)).foregroundStyle(palette.text)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(palette.raised, in: .rect(cornerRadius: palette.control))
            .overlay { RoundedRectangle(cornerRadius: palette.control).strokeBorder(palette.border) }
            .contentShape(.rect)
            .opacity(enabled ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(value ?? "")
    }
}

struct EekrIconButtonStyle: ButtonStyle {
    @Environment(\.eekr) private var palette
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(palette.accent)
            .frame(width: 44, height: 44)
            .modifier(EekrGlassControl())
            .contentShape(.rect)
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
    }
}

private struct EekrGlassControl: ViewModifier {
    @Environment(\.eekr) private var palette
    @Environment(\.accessibilityReduceTransparency) private var reduced
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), palette.glass && !reduced {
            content.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            content.background(palette.raised, in: .rect(cornerRadius: palette.control))
                .overlay { RoundedRectangle(cornerRadius: palette.control).strokeBorder(palette.border) }
        }
    }
}

struct EekrCaption: View {
    @Environment(\.eekr) private var palette
    let value: String
    var tone: Color?
    init(_ value: String, tone: Color? = nil) { self.value = value; self.tone = tone }
    var body: some View { Text(value).font(EekrType.body(12, .caption)).foregroundStyle(tone ?? palette.muted) }
}
struct EekrEmpty: View {
    let title: String
    var detail: String = ""
    var body: some View {
        EekrCard {
            Text(title).font(EekrType.brand(14))
            if !detail.isEmpty { EekrCaption(detail) }
        }
    }
}
struct EekrProgress: View {
    @Environment(\.eekr) private var palette
    let value: Double
    var body: some View {
        ProgressView(value: min(1, max(0, value))).tint(palette.accent)
    }
}
struct EekrField: View {
    @Environment(\.eekr) private var palette
    let label: String
    @Binding var value: String
    var secure = false
    var multiline = false
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            EekrCaption(label)
            Group {
                if secure { SecureField(label, text: $value).textContentType(.password).autocorrectionDisabled() }
                else { TextField(label, text: $value, axis: multiline ? .vertical : .horizontal) }
            }
            .font(EekrType.body())
            .padding(11)
            .background(palette.background, in: .rect(cornerRadius: palette.control))
            .overlay { RoundedRectangle(cornerRadius: palette.control).strokeBorder(palette.border) }
            .accessibilityLabel(label)
        }
    }
}

func formattedAverage(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(2)).locale(Locale(identifier: "ru_RU")))
}
