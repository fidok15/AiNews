import SwiftUI

/// One sRGB colour, kept as a number so contrast can be checked in tests.
struct Hex: Equatable, Sendable, ExpressibleByIntegerLiteral {
    let value: UInt32
    init(integerLiteral value: UInt32) { self.value = value }

    private var channels: [Double] {
        [16, 8, 0].map { Double((value >> $0) & 0xFF) / 255 }
    }

    var c: Color { Color(.sRGB, red: channels[0], green: channels[1], blue: channels[2]) }

    /// This colour with `other` laid over it at `alpha`.
    func under(_ other: Hex, _ alpha: Double) -> Hex {
        let mixed = zip(channels, other.channels).map { UInt32((($0 * (1 - alpha) + $1 * alpha) * 255).rounded()) }
        return Hex(integerLiteral: mixed[0] << 16 | mixed[1] << 8 | mixed[2])
    }

    /// WCAG relative luminance.
    var luminance: Double {
        let linear = channels.map { $0 <= 0.03928 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    /// WCAG contrast ratio against another colour.
    func contrast(_ other: Hex) -> Double {
        let (a, b) = (luminance, other.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

/// The glass palette. The ground is not a colour: it is the system material with a veil
/// over it, so the desktop shows through. Text is the ink at full strength or dimmed.
struct Theme: Equatable, Sendable {
    /// Text. Secondary text is the ink at `dim`.
    let ink: Hex
    let dim: Double
    /// Laid over the system material so text passes contrast on any wallpaper.
    let veil: Hex
    let veilOpacity: Double
    /// What the system material is taken to be where it cannot be had: in offscreen
    /// renders and in the contrast test.
    let material: Hex
    let materialOpacity: Double
    /// The wallpaper that is hardest on the text: white under dark glass, black under light.
    let hardestWallpaper: Hex
    /// The whole ground when Reduce Transparency is on.
    let solid: Hex
    /// Selection: the filled tab. `onAccent` is the text on it.
    let accent: Hex
    let onAccent: Hex
    /// The app mark, a pinned pin, the keyboard outline.
    let tint: Hex
    /// The selected period and the text on it.
    let capsule: Hex
    let onCapsule: Hex
    /// Status dots.
    let ok: Hex
    let warn: Hex
    /// A chip is its tint at `chipFill` over the ground, lettered in the tint pulled
    /// towards the ink by `chipInk`.
    let chipFill: Double
    let chipInk: Double

    static let dark = Theme(
        ink: 0xFFFFFF, dim: 0.66, veil: 0x000000, veilOpacity: 0.35,
        material: 0x282828, materialOpacity: 0.62, hardestWallpaper: 0xFFFFFF, solid: 0x1E1E1E,
        accent: 0x1D6FD6, onAccent: 0xFFFFFF, tint: 0x4DA3FF, capsule: 0xF2F2F4, onCapsule: 0x1C1C1E,
        ok: 0x30D158, warn: 0xFF9F0A, chipFill: 0.25, chipInk: 0.85
    )
    static let light = Theme(
        ink: 0x000000, dim: 0.62, veil: 0xFFFFFF, veilOpacity: 0.35,
        material: 0xF6F6F6, materialOpacity: 0.72, hardestWallpaper: 0x000000, solid: 0xF2F2F2,
        accent: 0x1D6FD6, onAccent: 0xFFFFFF, tint: 0x0A60C8, capsule: 0xFFFFFF, onCapsule: 0x1C1C1E,
        ok: 0x1FA345, warn: 0xD9780A, chipFill: 0.25, chipInk: 0.62
    )

    var secondary: Color { ink.c.opacity(dim) }
    var separator: Color { ink.c.opacity(0.12) }

    /// The glass over the wallpaper that is hardest on the text.
    var hardestGround: Hex {
        hardestWallpaper.under(material, materialOpacity).under(veil, veilOpacity)
    }

    func chipText(_ tint: Hex) -> Hex { tint.under(ink, chipInk) }
}

/// One tint per source, the same everywhere it appears. Hacker News is orange.
enum Tint {
    static let neutral: Hex = 0x8E8E93
    static let hackerNews: Hex = 0xF26522

    private static let sources: [String: Hex] = [
        "openai": 0x19A37F, "anthropic": 0xC8704F, "deepmind": 0x5B6CF0, "google_deepmind": 0x5B6CF0,
        "google_ai": 0x9B6BE8, "google": 0x9B6BE8, "mistral": 0xE5484D, "hf_blog": 0xD9A400,
        "huggingface": 0xD9A400, "huggingface_blog": 0xD9A400, "nvidia": 0x76B900, "meta_ai": 0x1E9BF0,
        "meta": 0x1E9BF0, "hackernews": hackerNews, "reddit": 0xE0507A,
    ]

    private static let languages: [String: Hex] = [
        "Python": 0x3572A5, "Rust": 0xDEA584, "Go": 0x00ADD8, "TypeScript": 0x3178C6, "JavaScript": 0xD9C63A,
        "Swift": 0xF05138, "C++": 0xF34B7D, "Zig": 0xEC915C, "Kotlin": 0xA97BFF, "Java": 0xB07219,
    ]

    static func source(_ source: String) -> Hex { sources[source] ?? neutral }
    static func language(_ language: String) -> Hex { languages[language] ?? neutral }
    static var all: [Hex] { Array(sources.values) + Array(languages.values) + [neutral] }
}

private struct ThemeKey: EnvironmentKey {
    static let defaultValue = Theme.dark
}

private struct StandInKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }

    /// True in offscreen renders, where materials and glass do not draw: flat stand-ins
    /// are used instead.
    var standIn: Bool {
        get { self[StandInKey.self] }
        set { self[StandInKey.self] = newValue }
    }
}

/// The type scale, by role. The system font throughout. Views ask for a role, never a size.
@MainActor
enum Face {
    static let appName = Font.system(size: 20.5, weight: .bold)
    static let title = Font.system(size: 15, weight: .semibold)   // row titles
    static let body = Font.system(size: 12.5)                       // descriptions, abstracts
    static let meta = Font.system(size: 12)                         // the line under a title
    static let number = Font.system(size: 12, weight: .semibold).monospacedDigit()
    static let rank = Font.system(size: 13, weight: .semibold).monospacedDigit()
    static let chip = Font.system(size: 11, weight: .medium)
    static let segment = Font.system(size: 12.5, weight: .medium)   // Daily, Weekly, Monthly
    static let tab = Font.system(size: 13, weight: .medium)
    static let footer = Font.system(size: 10.5)
    static let icon = Font.system(size: 13, weight: .medium)        // pin, gear, refresh
}

/// Every animation, by what it is for.
@MainActor
enum Motion {
    /// The selected capsule sliding between tabs and periods, and the list following it.
    static let tab = Animation.spring(response: 0.38, dampingFraction: 0.82)
    static let period = Animation.spring(response: 0.38, dampingFraction: 0.82)
    static let reload = Animation.spring(response: 0.5, dampingFraction: 0.85)
    static let unfold = Animation.spring(response: 0.36, dampingFraction: 0.86)
    static let pin = Animation.spring(response: 0.34, dampingFraction: 0.5)
    /// Unpinning is quicker and quieter than pinning.
    static let unpin = Animation.easeOut(duration: 0.12)
    static let hover = Animation.easeOut(duration: 0.14)
    static let press = Animation.spring(response: 0.22, dampingFraction: 0.7)
    static let scroll = Animation.easeOut(duration: 0.2)
    /// The cross-fade that replaces movement under Reduce Motion, and short fades elsewhere.
    static let fade = Animation.easeOut(duration: 0.2)
    static let spin = Animation.linear(duration: 0.9).repeatForever(autoreverses: false)
    static let pulse = Animation.easeOut(duration: 1.1).repeatForever(autoreverses: false)

    /// Opening the popover: header, tabs, then the rows from the top, then the footer.
    static func entrance(step: Int) -> Animation {
        .spring(response: 0.42, dampingFraction: 0.84).delay(Double(min(step, 9)) * 0.035)
    }
}

/// Fixed geometry of the popover.
enum Layout {
    static let popover = CGSize(width: 420, height: 640)
    static let header: CGFloat = 54
    static let footer: CGFloat = 30
    /// Left and right edge of text.
    static let margin: CGFloat = 16
    /// How far a row's highlight sits inside the popover's edge.
    static let rowInset: CGFloat = 6
}

/// In this SDK `@State` is a macro whose compiler plugin ships with Xcode only. Under
/// Command Line Tools the property wrapper is still there; this name reaches it.
typealias Stored = SwiftUI.State

// MARK: Glass

/// The popover's ground: the system material with the veil over it. Solid when Reduce
/// Transparency is on. In offscreen renders a flat colour stands in for the material.
struct Ground: View {
    @Environment(\.theme) private var t
    @Environment(\.standIn) private var standIn
    @Environment(\.accessibilityReduceTransparency) private var solid

    var body: some View {
        if solid {
            t.solid.c
        } else {
            ZStack {
                if standIn { t.material.c.opacity(t.materialOpacity) } else { Material() }
                t.veil.c.opacity(t.veilOpacity)
            }
        }
    }

    private struct Material: NSViewRepresentable {
        func makeNSView(context: Context) -> NSVisualEffectView {
            let view = NSVisualEffectView()
            view.material = .popover
            view.blendingMode = .behindWindow
            view.state = .active
            return view
        }

        func updateNSView(_ view: NSVisualEffectView, context: Context) {}
    }
}

/// A control bar (the period switch, the tabs): Liquid Glass where the system has it,
/// a faint fill of the ink elsewhere.
struct GlassBar<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.theme) private var t
    @Environment(\.standIn) private var standIn

    func body(content: Content) -> some View {
        if #available(macOS 26, *), !standIn {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(shape.fill(t.ink.c.opacity(0.09)))
                .overlay(shape.stroke(t.ink.c.opacity(0.08), lineWidth: 1))
        }
    }
}

/// The small scale response of anything that is pressed.
struct Press: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(Motion.press, value: configuration.isPressed)
    }
}
