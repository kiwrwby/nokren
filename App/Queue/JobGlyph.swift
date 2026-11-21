import NokrenCore
import SwiftUI

/// Leading square of a row: an image preview or the operation symbol, plus a state badge in the corner.
struct JobGlyph: View {
    enum Badge: Equatable {
        case done, failed, cancelled

        var symbol: String {
            switch self {
            case .done: "checkmark.circle.fill"
            case .failed: "exclamationmark.circle.fill"
            case .cancelled: "minus.circle.fill"
            }
        }

        var color: Color {
            switch self {
            case .done: Theme.accent
            case .failed: Theme.failure
            case .cancelled: .secondary
            }
        }

        var label: String {
            switch self {
            case .done: "Done"
            case .failed: "Failed"
            case .cancelled: "Cancelled"
            }
        }
    }

    let spec: JobSpec
    let preview: URL?
    let badge: Badge?

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let preview {
                Thumbnail(url: preview)
            } else {
                Image(systemName: "arrow.down")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: Theme.Size.glyph, height: Theme.Size.glyph)
                    .background(Theme.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
            }
            if let badge {
                Image(systemName: badge.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white, badge.color)
                    .contentTransition(.symbolEffect(.replace))
                    .background(Circle().fill(.background).padding(-1.5))
                    .offset(x: 4, y: 4)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(badge?.label ?? "In progress")
    }
}
