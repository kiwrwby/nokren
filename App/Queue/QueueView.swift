import NokrenCore
import SwiftUI

struct QueueView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let jobs = Array(model.queue.jobs.reversed())
        let live = Set(jobs.map(\.id))
        let recent = Array(model.history.entries.filter { !live.contains($0.id) }.prefix(50))

        if jobs.isEmpty && recent.isEmpty {
            EmptyQueue()
                .opacity(model.intake == nil ? 1 : 0)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.Space.hair) {
                    if !jobs.isEmpty {
                        SectionLabel(title: "Queue", count: jobs.count) {
                            if jobs.contains(where: { $0.state.isFinished }) {
                                Button("Clear", action: model.queue.removeFinished)
                                    .buttonStyle(.plain)
                                    .help("Clear finished (⌘K)")
                            }
                        }
                        .padding(.horizontal, Theme.Space.small)
                        .padding(.vertical, Theme.Space.small)

                        ForEach(jobs) { job in
                            JobRow(job: job)
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
                        }
                    }
                    if !recent.isEmpty {
                        SectionLabel(title: "Recent", count: nil) {
                            Button("Clear", action: model.history.clear)
                                .buttonStyle(.plain)
                        }
                        .padding(.horizontal, Theme.Space.small)
                        .padding(.top, Theme.Space.large)
                        .padding(.bottom, Theme.Space.small)

                        ForEach(recent) { HistoryRow(entry: $0) }
                    }
                }
                .padding(.horizontal, Theme.Space.medium)
                .padding(.bottom, Theme.Space.medium)
                .animation(Theme.motion(reduceMotion), value: jobs.map(\.id))
            }
        }
    }
}
