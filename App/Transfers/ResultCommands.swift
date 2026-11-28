import NokrenCore
import SwiftUI

/// File menu commands for the selected rows' results, so every result action is reachable from the
/// keyboard (shortcuts, or the menu bar with Full Keyboard Access).
struct ResultCommands: Commands {
    let model: AppModel
    @FocusedValue(\.transferSelection) private var selection

    var body: some Commands {
        CommandGroup(after: .newItem) {
            let ids = selection ?? []
            let files = model.resultFiles(ids)
            let usable = files.filter(\.isUsable)
            Divider()
            Button("Open Result") { model.openOutputs(ids) }
                .keyboardShortcut(.downArrow)
                .disabled(files.isEmpty)
            Button("Quick Look") { model.toggleQuickLook(ids) }
                .keyboardShortcut("y")
                .disabled(usable.isEmpty)
            Button("Show in Finder") { model.reveal(usable) }
                .keyboardShortcut("r")
                .disabled(usable.isEmpty)
            Menu("Result Actions") {
                ResultMenu(model: model, files: files)
            }
            .disabled(usable.isEmpty)
        }
    }
}
