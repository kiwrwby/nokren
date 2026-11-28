import Foundation

enum Intake: Equatable, Identifiable {
    case links([URL])
    case images([URL])
    case media([URL], mode: MediaSheet.Mode? = nil)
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
