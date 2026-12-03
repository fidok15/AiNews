import AiNewsCore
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

/// What is left of the palette. The ground is the popover's own Liquid Glass and text is
/// the system's vibrant label colours, so the only colours made here are the chips'. A
/// chip paints its own fill, `chipBase` with its tint at `chipTint`, at `chipOpacity`
/// over whatever the glass shows, and is lettered in the tint pulled towards the ink by
/// `chipInk`. The glass takes the colour of what lies behind the popover, so a chip that
/// let much of it through would be readable on one desktop and not on another; at
/// `chipOpacity` 1 the glass behind it does not matter.
struct Theme: Equatable, Sendable {
    let ink: Hex
    /// What the glass comes to under Reduce Transparency or Increase Contrast. Offscreen
    /// renders paint it.
    let solid: Hex
    let chipBase: Hex
    let chipTint: Double
    let chipOpacity: Double
    let chipInk: Double

    static let dark = Theme(ink: 0xFFFFFF, solid: 0x1E1E1E, chipBase: 0x1C1C1E, chipTint: 0.30, chipOpacity: 1, chipInk: 0.5)
    static let light = Theme(ink: 0x000000, solid: 0xF2F2F2, chipBase: 0xFFFFFF, chipTint: 0.16, chipOpacity: 1, chipInk: 0.45)

    /// The chip's own fill, painted at `chipOpacity`.
    func chipFill(_ tint: Hex) -> Hex { chipBase.under(tint, chipTint) }
    /// What a chip shows with `glass` behind it.
    func chip(_ tint: Hex, on glass: Hex) -> Hex { glass.under(chipFill(tint), chipOpacity) }
    /// The notice's ground: a chip's fill without a tint of its own, lettered in the ink.
    var notice: Hex { chipFill(Tint.neutral) }
    /// The tint pulled towards the ink by `chipInk`, and further, in steps of 0.05, while
    /// it stays under 4.5:1 on the chip's fill. Every source and topic tint passes at
    /// `chipInk`; only a pale tint such as JavaScript's yellow on light goes further. The
    /// fill is opaque (`chipOpacity` 1), so the glass behind it does not change the ratio.
    func chipText(_ tint: Hex) -> Hex {
        var pull = chipInk
        while pull < 1, tint.under(ink, pull).contrast(chipFill(tint)) < 4.5 { pull += 0.05 }
        return tint.under(ink, min(pull, 1))
    }
}

/// One tint per source, the same everywhere it appears. Hacker News is orange. A
/// language chip is tinted with the language's GitHub colour.
enum Tint {
    static let neutral: Hex = 0x8E8E93
    static let hackerNews: Hex = 0xF26522

    private static let sources: [String: Hex] = [
        "openai": 0x19A37F, "anthropic": 0xC8704F, "deepmind": 0x5B6CF0, "google_ai": 0x9B6BE8,
        "mistral": 0xE5484D, "huggingface": 0xD9A400, "huggingface_blog": 0xD9A400, "nvidia": 0x76B900,
        "meta_ai": 0x1E9BF0, "hackernews": hackerNews, "reddit": 0xE0507A,
        "google_research": 0x4285F4, "microsoft_research": 0x00A4EF, "apple_ml": 0x8A94A6,
        "the_verge": 0xE33CA0, "techcrunch": 0x0E9F5B, "ars_technica": 0xE36A2E,
        "mit_tech_review": 0xD3343F, "the_decoder": 0x2BB3C0,
        "simon_willison": 0x6E9F3A, "latent_space": 0x7C5CFF, "import_ai": 0xB8862B,
        "lobsters": 0xC2362B,
    ]

    static func source(_ source: String) -> Hex { sources[source] ?? neutral }
    /// A language's GitHub colour (`Languages`), the tint of its chip, which goes through
    /// the same `chipFill` and `chipText` as a source's. A language not in the table gets
    /// the neutral chip.
    static func language(_ language: String) -> Hex { Languages.colors[language] ?? neutral }

    /// A topic keeps one tint, picked from the key itself so new topics need no entry here.
    private static let topics: [Hex] = [0x5B6CF0, 0x19A37F, 0xE5484D, 0xD9A400, 0x9B6BE8, 0x1E9BF0, 0xC8704F]
    static func topic(_ key: String) -> Hex { topics[key.unicodeScalars.reduce(0) { $0 + Int($1.value) } % topics.count] }
    static var all: [Hex] { Array(sources.values) + topics + Array(Languages.colors.values) + [neutral] }
}

private struct ThemeKey: EnvironmentKey {
    static let defaultValue = Theme.dark
}

extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }

}

/// The type scale, by role: the system's text styles for macOS, so sizes, tracking and
/// line heights are Apple's. Views ask for a role, never a size.
@MainActor
enum Face {
    static let appName = Font.title2.bold()                 // 17
    static let title = Font.title3.weight(.semibold)        // 15, row titles
    static let body = Font.callout                          // 12, descriptions, abstracts
    static let meta = Font.callout                          // the line under a title
    static let number = Font.callout.weight(.semibold).monospacedDigit()
    static let rank = Font.body.weight(.semibold).monospacedDigit()
    static let section = Font.body.weight(.semibold)        // 13, the headers of Saved
    static let action = Font.callout.weight(.semibold)      // the notice's Undo and Dismiss
    static let chip = Font.subheadline.weight(.medium)      // 11
    static let footer = Font.footnote                      // 10
    static let icon = Font.body.weight(.medium)             // the pin
    /// Small glyphs inside a line of facts: the symbol takes the weight of the text.
    static let glyph = Font.caption2.weight(.semibold)
}

/// Every animation, by what it is for.
@MainActor
enum Motion {
    /// The list following the tab and the period. The controls themselves are the
    /// system's and move on their own.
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
    static let pulse = Animation.easeOut(duration: 1.1).repeatForever(autoreverses: false)
    /// Reduce Motion, for the model, which has no view environment to read it from.
    @MainActor static var calm: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Opening the popover: the rows from the top, a beat apart. The bars do not take part.
    static func entrance(step: Int) -> Animation {
        .spring(response: 0.42, dampingFraction: 0.84).delay(Double(min(step, 9)) * 0.035)
    }
}

/// Fixed geometry of the popover. Control sizes are the system's and are not set here.
enum Layout {
    static let popover = CGSize(width: 420, height: 640)
    /// Left and right edge of text.
    static let margin: CGFloat = 16
    /// How far a row's highlight sits inside the popover's edge.
    static let rowInset: CGFloat = 6
}

/// In this SDK `@State` is a macro whose compiler plugin ships with Xcode only. Under
/// Command Line Tools the property wrapper is still there; this name reaches it.
typealias Stored = SwiftUI.State

// MARK: Shapes

/// Corners that share a centre with the popover's where the system knows its shape, and
/// never fall under `minimum`.
func concentric(_ minimum: CGFloat) -> ConcentricRectangle {
    ConcentricRectangle(corners: .concentric(minimum: .fixed(minimum)), isUniform: true)
}

/// The press response of the links inside a row. They are content, so they get no glass;
/// the controls above the list use the system's glass styles.
struct Press: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(Motion.press, value: configuration.isPressed)
    }
}

// MARK: Appearance

/// A choice with a name in Settings, also what `--stage` options take.
protocol Titled { var title: String { get } }
extension Appearance.Scheme: Titled {}
extension Appearance.Glass: Titled {}
extension Appearance.Accent: Titled {}
extension RepoRanking: Titled {
    var title: String {
        switch self {
        case .github: "GitHub Trending"
        case .trendshift: "Trendshift"
        }
    }
}

extension Appearance.Scheme {
    /// nil follows the system, live.
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

extension Appearance.Glass {
    var title: String {
        switch self {
        case .regular: "Regular"
        case .solid: "Solid"
        }
    }

    /// What Solid paints behind the popover's content: the system's window ground, which
    /// carries its own dark and Increase Contrast variants. Regular paints nothing.
    static let solidGround = Color(nsColor: .windowBackgroundColor)
}

extension Appearance.Accent {
    var title: String {
        switch self {
        case .system: "System"
        case .blue: "Blue"
        case .purple: "Purple"
        case .pink: "Pink"
        case .orange: "Orange"
        case .green: "Green"
        case .graphite: "Graphite"
        }
    }

    /// The colour in light and in dark, nil for the system accent. Darker than the system
    /// colours of the same name in light and lighter in dark: the system letters a segment
    /// filled with it white in light and black in dark, and that label keeps 4.5:1 on every
    /// ground (`everyAccentKeepsTheSelectedLabelReadable`).
    var hex: (light: Hex, dark: Hex)? {
        switch self {
        case .system: nil
        case .blue: (0x005CC0, 0x5AB0FF)
        case .purple: (0x8638BC, 0xD08CFF)
        case .pink: (0xBE214B, 0xFF8AA6)
        case .orange: (0x9A4800, 0xFFAB5E)
        case .green: (0x1A6D32, 0x5FD982)
        case .graphite: (0x5B5B60, 0xBCBCC2)
        }
    }

    /// The tint for the popover: nil keeps the system's accent untouched.
    var color: Color? {
        hex.map { hex in
            Color(nsColor: NSColor(name: nil) { appearance in
                let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return NSColor((dark ? hex.dark : hex.light).c)
            })
        }
    }

    /// The keyboard outline: the system's focus colour unless an accent is picked.
    var focus: Color { color ?? Color(nsColor: .keyboardFocusIndicatorColor) }
}
