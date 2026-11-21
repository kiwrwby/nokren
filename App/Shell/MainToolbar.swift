import SwiftUI

struct MainToolbar: ToolbarContent {
    let activeJobs: Int

    var body: some ToolbarContent {
        // The wordmark and the activity readout are labels, not controls: keep them off the toolbar glass.
        if #available(macOS 26, *) {
            ToolbarItem(placement: .navigation) { Wordmark() }
                .sharedBackgroundVisibility(.hidden)
            if activeJobs > 0 {
                ToolbarItem(placement: .primaryAction) { ActivityChip(count: activeJobs) }
                    .sharedBackgroundVisibility(.hidden)
            }
        } else {
            ToolbarItem(placement: .navigation) { Wordmark() }
            if activeJobs > 0 {
                ToolbarItem(placement: .primaryAction) { ActivityChip(count: activeJobs) }
            }
        }
        ToolbarItem(placement: .primaryAction) {
            SettingsLink {
                Label("Settings", systemImage: "gearshape")
            }
            .help("Settings (⌘,)")
        }
    }
}
