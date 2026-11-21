import NokrenCore
import SwiftUI

/// The single entry point: paste or type a link, or pick files. The whole window also accepts drops.
struct Composer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var text = ""
    @State private var rejections = 0
    @FocusState private var isFocused: Bool

    private var hasLink: Bool { !InputClassifier.links(in: text).isEmpty }

    var body: some View {
        HStack(spacing: Theme.Space.small) {
            Image(systemName: hasLink ? "link" : "tray.and.arrow.down")
                .font(.body.weight(.medium))
                .foregroundStyle(hasLink ? Theme.accent : .secondary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 20)
                .accessibilityHidden(true)

            TextField("Paste a link or drop files", text: $text)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onSubmit(submit)
                .accessibilityLabel("Link to download")

            if hasLink {
                Button(action: submit) {
                    HStack(spacing: Theme.Space.tight + 2) {
                        Text("Add")
                        Keycap("⏎")
                    }
                }
                .buttonStyle(.pill)
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            } else {
                Keycap("⌘V")
                    .transition(.opacity)
                Button("Choose…", action: model.chooseInputs)
                    .buttonStyle(.pill)
                    .help("Choose images or a folder (⌘O)")
            }
        }
        .padding(.leading, Theme.Space.medium + 2)
        .padding(.trailing, Theme.Space.small)
        .frame(height: Theme.Size.composerHeight)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.card)
                .strokeBorder(isFocused ? Theme.keyStroke : Theme.hairline, lineWidth: 1)
        )
        .modifier(Shake(travel: reduceMotion ? 0 : CGFloat(rejections)))
        .animation(Theme.quick(reduceMotion), value: isFocused)
        .animation(Theme.quick(reduceMotion), value: hasLink)
        .focusEffectDisabled()
    }

    private func submit() {
        model.receive(text: text)
        if hasLink {
            text = ""
        } else if !text.isEmpty {
            withAnimation(.linear(duration: 0.3)) { rejections += 1 }
        }
    }
}
