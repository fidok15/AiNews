import SwiftUI

/// One sRGB colour, kept as a number so contrast can be checked in tests.
struct Hex: Equatable, Sendable, ExpressibleByIntegerLiteral {
    let value: UInt32
    init(integerLiteral value: UInt32) { self.value = value }

    private var channels: [Double] {
        [16, 8, 0].map { Double((value >> $0) & 0xFF) / 255 }
    }

    var c: Color { Color(.sRGB, red: channels[0], green: channels[1], blue: channels[2]) }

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

/// The cyanotype palette. Brass is for the pin and saved things only; madder only for
/// what is rising fast right now.
struct Theme: Equatable, Sendable {
    let ground, surface, ink, quiet, brass, madder: Hex

    /// Primary appearance: white line work on a Prussian blue ground.
    static let dark = Theme(
        ground: 0x0E2A47, surface: 0x163A5F, ink: 0xF3F6F8,
        quiet: 0x9CCFE3, brass: 0xE0B04A, madder: 0xEE8096
    )
    /// Inverted: blue ink on paper white. Quiet, brass and madder are darkened to stay readable.
    static let light = Theme(
        ground: 0xF3F6F8, surface: 0xE4ECF2, ink: 0x0E2A47,
        quiet: 0x2F5F82, brass: 0x7D5A0C, madder: 0xB02C49
    )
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

/// The type scale, by role. Futura for lettering and numbers, like the lettering on a
/// technical drawing; Charter for reading. Both ship with macOS, so nothing is bundled.
/// Views ask for a role, never for a face or a size.
@MainActor
enum Face {
    static func lettering(_ size: CGFloat) -> Font { .custom("Futura-Medium", fixedSize: size) }
    static func reading(_ size: CGFloat) -> Font { .custom("Charter-Roman", fixedSize: size) }

    static let caption = lettering(11.5)   // plate captions, small counts
    static let label = lettering(12.5)     // source names, facts, day headings
    static let button = lettering(14)
    static let name = lettering(14.5)      // owner/name of a repository
    static let tab = lettering(15)
    static let number = lettering(17)      // the number a row is ranked by
    static let display = lettering(21)     // the number in the detail, a repository's title there

    static let meta = reading(12.5)        // the quiet line under a title
    static let note = reading(13.5)        // folded headlines, notices, plate labels
    static let body = reading(14.5)        // abstracts and descriptions
    static let title = reading(15)         // paper and article titles in lists
    static let heading = Font.custom("Charter-Bold", fixedSize: 21)
    static let byline = Font.custom("Charter-Italic", fixedSize: 13.5)
}

/// Every animation and physical constant, by what it is for.
@MainActor
enum Motion {
    static let tab = Animation.spring(response: 0.42, dampingFraction: 0.86)
    static let period = Animation.spring(response: 0.5, dampingFraction: 0.82)
    static let reload = Animation.spring(response: 0.5, dampingFraction: 0.85)
    static let unfold = Animation.spring(response: 0.38, dampingFraction: 0.86)
    static let sheetOpen = Animation.spring(response: 0.46, dampingFraction: 0.82)
    static let sheetClose = Animation.spring(response: 0.36, dampingFraction: 0.9)
    static let pin = Animation.spring(response: 0.4, dampingFraction: 0.8)
    /// Unpinning is quicker and quieter than pinning.
    static let unpin = Animation.easeOut(duration: 0.13)
    static let lift = Animation.spring(response: 0.3, dampingFraction: 0.7)
    static let hover = Animation.easeOut(duration: 0.12)
    static let scroll = Animation.easeOut(duration: 0.2)
    /// The cross-fade that replaces movement under Reduce Motion, and short fades elsewhere.
    static let fade = Animation.easeOut(duration: 0.2)
    static let expose = Animation.easeInOut(duration: 0.35)
    static let exposing = Animation.easeOut(duration: 0.9).repeatForever(autoreverses: false)
    static let pinDrop = Spring(response: 0.26, dampingRatio: 0.45)
    static let bump = Spring(response: 0.3, dampingRatio: 0.4)

    /// Rows come up after the plate, top row first.
    static func develop(row: Int) -> Animation {
        .easeOut(duration: 0.55).delay(0.3 + Double(min(row, 12)) * 0.05)
    }

    // The plate.
    /// Seconds for a mark to develop, and to fade back when it leaves the period.
    static let developTime = 0.8
    static let fadeTime = 0.5
    /// How far a mark drifts from home, in points, and the spring that brings it back.
    static let drift: CGFloat = 2.6
    static let stiffness: CGFloat = 38
    static let damping: CGFloat = 7.5
}

/// Fixed geometry of the popover, shared by the views and the plate simulation.
enum Layout {
    static let popover = CGSize(width: 420, height: 640)
    static let header: CGFloat = 50
    static let plateOrigin = CGPoint(x: 12, y: header + 6)
    static let plate = CGSize(width: 396, height: 250)
    /// The part of the plate the marks live in; the strip below holds the period scale.
    static let field = CGSize(width: 396, height: 208)
    static let sheet = CGRect(x: 10, y: 10, width: 400, height: 620)
    /// Left edge of text in lists and the header.
    static let margin: CGFloat = 20
    /// Gap between a row's leading column (number or source) and its text.
    static let gap: CGFloat = 12
}

/// In this SDK `@State` is a macro whose compiler plugin ships with Xcode only. Under
/// Command Line Tools the property wrapper is still there; this name reaches it.
typealias Stored = SwiftUI.State
