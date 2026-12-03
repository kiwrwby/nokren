import SwiftUI

struct SavingsText: View {
    let change: Double?

    var body: some View {
        if let change {
            let smaller = change < 0
            // Left-to-right isolate: in an Arabic or Urdu row the bare sign otherwise lands after the number ("95%−").
            Text(verbatim: "\u{2066}\(smaller ? "−" : "+")\(Formatting.percent(abs(change)))\u{2069}")
                .foregroundStyle(smaller ? Color.green : .secondary)
                .accessibilityLabel(smaller ? Text("\(Formatting.percent(abs(change))) smaller") : Text("\(Formatting.percent(change)) larger"))
        }
    }
}
