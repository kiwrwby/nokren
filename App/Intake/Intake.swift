import Foundation

/// What the user just handed over, waiting for them to pick an action.
enum Intake: Equatable {
    case links([URL])
    case images([URL])
    case unsupported([URL])

    /// Stable identity per kind, so switching links → images animates as a replacement while adding more
    /// links to an open card does not.
    var kind: String {
        switch self {
        case .links: "links"
        case .images: "images"
        case .unsupported: "unsupported"
        }
    }
}
