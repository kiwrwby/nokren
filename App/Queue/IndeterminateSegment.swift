import SwiftUI

struct IndeterminateSegment: View {
    let width: CGFloat
    @State private var isSweeping = false

    var body: some View {
        Capsule()
            .fill(Theme.accent.opacity(0.85))
            .frame(width: width * 0.28)
            .offset(x: isSweeping ? width : -width * 0.28)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: false)) { isSweeping = true }
            }
    }
}
