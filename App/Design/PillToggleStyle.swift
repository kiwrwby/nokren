import SwiftUI

/// Option chip. State is shown by a checkmark as well as tint, so it never depends on color alone.
struct PillToggleStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: Theme.Space.tight) {
                Image(systemName: configuration.isOn ? "checkmark" : "plus")
                    .font(.caption.weight(.bold))
                    .contentTransition(.symbolEffect(.replace))
                    .accessibilityHidden(true)
                configuration.label
            }
            .font(.callout)
            .padding(.horizontal, Theme.Space.medium - 2)
            .padding(.vertical, Theme.Space.tight + 1)
            .background(configuration.isOn ? Theme.selected : Theme.fill, in: Capsule())
            .foregroundStyle(configuration.isOn ? .primary : .secondary)
            .contentShape(Capsule())
        }
        .buttonStyle(PressScale())
        .animation(Theme.quick(reduceMotion), value: configuration.isOn)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

extension ToggleStyle where Self == PillToggleStyle {
    static var pill: PillToggleStyle { PillToggleStyle() }
}
