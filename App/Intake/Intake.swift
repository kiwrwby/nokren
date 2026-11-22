import Foundation

/// What the user just handed over, waiting for them to confirm options in the add sheet.
enum Intake: Equatable, Identifiable {
    /// Empty when opened from "Add Link" without anything pasted yet.
    case links([URL])
    case images([URL])
    case media([URL])
    case documents([URL])
    case unsupported([URL])

    /// One sheet per kind: adding more links to an open sheet updates it instead of replacing it.
    var id: String {
        switch self {
        case .links: "links"
        case .images: "images"
        case .media: "media"
        case .documents: "documents"
        case .unsupported: "unsupported"
        }
    }
}
