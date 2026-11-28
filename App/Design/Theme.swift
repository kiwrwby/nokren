import SwiftUI

/// Never hard-code a tint: the accent follows System Settings, or the AccentColor asset under Multicolor.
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

    static func motion(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.32)
    }
}
