import SwiftUI

/// Shared metrics. Colors come from the system: the accent is `Color.accentColor` (the user's choice in
/// System Settings, or our AccentColor asset when they pick Multicolor); never hard-code a tint.
enum Theme {
    static let failure = Color.red

    enum Space {
        static let tight: CGFloat = 4
        static let small: CGFloat = 8
        static let medium: CGFloat = 12
        static let large: CGFloat = 16
        static let wide: CGFloat = 20
    }

    enum Radius {
        static let thumbnail: CGFloat = 5
        static let panel: CGFloat = 22
    }

    /// Critically damped: things arrive, they don't wobble. Reduce Motion gets a short cross-fade timing.
    static func motion(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.32)
    }
}
