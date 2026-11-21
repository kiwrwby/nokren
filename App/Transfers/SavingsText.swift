import SwiftUI

/// "−82%" when the file got smaller, "+12%" when it grew, nothing for downloads.
struct SavingsText: View {
    let change: Double?

    var body: some View {
        if let change {
            let smaller = change < 0
            Text("\(smaller ? "−" : "+")\(Formatting.percent(abs(change)))")
                .foregroundStyle(smaller ? Color.green : .secondary)
                .accessibilityLabel(smaller ? "\(Formatting.percent(abs(change))) smaller" : "\(Formatting.percent(change)) larger")
        }
    }
}
