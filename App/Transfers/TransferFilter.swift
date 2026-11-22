import Foundation

enum TransferFilter: String, CaseIterable, Identifiable {
    case all, active, completed, stopped, failed, downloads, images, media, documents

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .active: "Active"
        case .completed: "Completed"
        case .stopped: "Stopped"
        case .failed: "Failed"
        case .downloads: "Downloads"
        case .images: "Images"
        case .media: "Media"
        case .documents: "Documents"
        }
    }

    var systemImage: String {
        switch self {
        case .all: "tray.full"
        case .active: "arrow.down.circle"
        case .completed: "checkmark.circle"
        case .stopped: "stop.circle"
        case .failed: "exclamationmark.triangle"
        case .downloads: "arrow.down.circle"
        case .images: "photo.on.rectangle"
        case .media: "film"
        case .documents: "doc.richtext"
        }
    }

    static let statusFilters: [TransferFilter] = [.all, .active, .completed, .stopped, .failed]
    static let kindFilters: [TransferFilter] = [.downloads, .images, .media, .documents]

    func includes(_ transfer: Transfer) -> Bool {
        switch self {
        case .all: true
        case .active: transfer.status == .active || transfer.status == .waiting
        case .completed: transfer.status == .done
        case .stopped: transfer.status == .cancelled
        case .failed: transfer.status == .failed
        case .downloads: transfer.isDownload
        case .images: transfer.spec.isImageConversion
        case .media: transfer.spec.isMediaConversion || transfer.spec.isTranscription
        case .documents: transfer.spec.isDocumentConversion
        }
    }
}
