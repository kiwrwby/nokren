import SwiftUI

struct SavingsText: View {
    let change: Double?

    var body: some View {
        if let change {
            let smaller = change < 0
            Text("\(smaller ? "−" : "+")\(Formatting.percent(abs(change)))")
                .foregroundStyle(smaller ? Color.green : .secondary)
                .accessibilityLabel(smaller ? Text("\(Formatting.percent(abs(change))) smaller") : Text("\(Formatting.percent(change)) larger"))
        }
    }
}
