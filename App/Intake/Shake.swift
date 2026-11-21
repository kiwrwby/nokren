import SwiftUI

/// Horizontal "no" shake for input that isn't a link. Each increment of `travel` plays one shake.
struct Shake: GeometryEffect {
    var travel: CGFloat

    var animatableData: CGFloat {
        get { travel }
        set { travel = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 5 * sin(travel * .pi * 4), y: 0))
    }
}
