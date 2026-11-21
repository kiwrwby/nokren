import SwiftUI

/// Every spacing, radius, color and timing in the app comes from here, so the whole UI moves as one system.
enum Theme {
    /// Signal orange: the only saturated color. Reserved for the primary action, live progress, size savings
    /// and the wordmark; everything else is neutral.
    static let accent = Color(red: 0.94, green: 0.46, blue: 0.20)
    static let hairline = Color.primary.opacity(0.09)
    static let keyStroke = Color.primary.opacity(0.18)
    static let surface = Color.primary.opacity(0.035)
    static let surfaceHover = Color.primary.opacity(0.06)
    static let fill = Color.primary.opacity(0.07)
    static let selected = Color.primary.opacity(0.16)
    /// Neutral tint for native controls (segments, sliders, menus) so the accent stays rare.
    static let control = Color.primary.opacity(0.55)
    static let failure = Color(red: 0.92, green: 0.33, blue: 0.30)

    enum Space {
        static let hair: CGFloat = 2
        static let tight: CGFloat = 4
        static let small: CGFloat = 8
        static let medium: CGFloat = 12
        static let large: CGFloat = 16
        static let wide: CGFloat = 20
    }

    enum Radius {
        static let chip: CGFloat = 7
        static let control: CGFloat = 9
        static let card: CGFloat = 14
    }

    enum Size {
        static let glyph: CGFloat = 34
        static let composerHeight: CGFloat = 46
        static let progressLine: CGFloat = 3
    }

    /// Technical labels: monospaced, small caps feel, slightly tracked.
    static let label = Font.caption.monospaced().weight(.medium)
    static let metric = Font.callout.monospacedDigit()
    static let detail = Font.caption.monospacedDigit()

    /// Critically damped by default: things arrive, they don't wobble. Reduce Motion gets a short cross-fade timing.
    static func motion(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.32)
    }

    static func quick(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.1) : .smooth(duration: 0.18)
    }
}
