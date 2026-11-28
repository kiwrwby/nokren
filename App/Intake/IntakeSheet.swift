import SwiftUI

struct IntakeSheet: View {
    let intake: Intake

    var body: some View {
        switch intake {
        case .links(let links):
            DownloadSheet(links: links)
        case .images(let images):
            ImageSheet(images: images)
        case .media(let files, let mode):
            MediaSheet(files: files, preferredMode: mode)
        case .documents(let files):
            DocumentSheet(files: files)
        case .unsupported(let files):
            UnsupportedSheet(files: files)
        }
    }
}
