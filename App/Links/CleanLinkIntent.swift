import AppIntents
import NokrenCore

/// Shortcuts action over the same `LinkCleaner` as the menu bar and CLI, with the user's exceptions.
struct CleanLinkIntent: AppIntent {
    static let title: LocalizedStringResource = "Clean Link"
    static let description = IntentDescription("Removes tracking parameters from a web link and unwraps redirect links, on this Mac without network requests. Signed and sign-in links come back unchanged.")

    @Parameter(title: "Link")
    var link: String

    static var parameterSummary: some ParameterSummary {
        Summary("Clean \(\.$link)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let result = SettingsStore().settings.links.cleaner.clean(link)
        guard result.status != .invalid else { throw NotALink() }
        return .result(value: result.cleaned)
    }

    struct NotALink: Error, CustomLocalizedStringResourceConvertible {
        var localizedStringResource: LocalizedStringResource { "That isn't a single web link." }
    }
}

struct NokrenShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CleanLinkIntent(), phrases: ["Clean a link with \(.applicationName)"], shortTitle: "Clean Link", systemImageName: "wand.and.sparkles")
    }
}
