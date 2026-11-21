import NokrenCore
import SwiftUI

struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDropTargeted = false
    @State private var drops = 0

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: Theme.Space.medium) {
                Composer()
                if let intake = model.intake {
                    IntakeView(intake: intake)
                        .id(intake.kind)
                        .transition(cardTransition)
                }
            }
            .padding(.horizontal, Theme.Space.wide)
            .padding(.top, Theme.Space.tight)
            .padding(.bottom, Theme.Space.medium)

            QueueView()
            ToolStatusBar()
        }
        // On the whole column, so the queue slides with the card instead of jumping under it.
        .animation(Theme.motion(reduceMotion), value: model.intake?.kind)
        .overlay {
            if isDropTargeted {
                DropOverlay()
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 1.01)))
            }
        }
        .animation(Theme.quick(reduceMotion), value: isDropTargeted)
        .dropDestination(for: URL.self, action: accept) { isDropTargeted = $0 }
        .sensoryFeedback(.alignment, trigger: drops)
        .onPasteCommand(of: [.fileURL, .url, .plainText]) { _ in model.pasteFromClipboard() }
        .toolbar { MainToolbar(activeJobs: model.activeJobCount) }
        .toolbarBackground(.hidden, for: .windowToolbar)
    }

    /// Emerges from the composer and folds back into it along the same path; leaving is quick so it never
    /// lingers over the queue that moves up beneath it.
    private var cardTransition: AnyTransition {
        if reduceMotion { return .opacity }
        let fold = AnyTransition.opacity.combined(with: .scale(scale: 0.98, anchor: .top)).combined(with: .offset(y: -8))
        return .asymmetric(insertion: fold, removal: fold.animation(.easeOut(duration: 0.12)))
    }

    private func accept(_ urls: [URL], at location: CGPoint) -> Bool {
        model.receive(urls)
        drops += 1
        return true
    }
}
