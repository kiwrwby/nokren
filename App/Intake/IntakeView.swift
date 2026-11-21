import SwiftUI

struct IntakeView: View {
    let intake: Intake

    var body: some View {
        switch intake {
        case .links(let links):
            DownloadCard(links: links)
        case .images(let images):
            ImageCard(images: images)
        case .unsupported(let files):
            UnsupportedCard(files: files)
        }
    }
}
