import SwiftUI

/// 常驻右下角的「跳过片头 / 跳过片尾」。
struct SkipButton: View {
    let suggestion: SkipSuggestion
    let action: () -> Void

    @Environment(\.isFocused) private var isFocused

    private var ringProgress: Double {
        min(max(suggestion.remaining / 10.0, 0.08), 1.0)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                ZStack {
                    Circle()
                        .stroke(.white.opacity(0.22), lineWidth: 3)
                    Circle()
                        .trim(from: 0, to: ringProgress)
                        .stroke(Color.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(Int(suggestion.remaining.rounded()))")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
                .frame(width: 40, height: 40)

                Text(suggestion.label)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 13)
            .tvGlassCapsule(selected: isFocused, interactive: true)
        }
        .buttonStyle(PosterButtonStyle(focusScale: 1.05))
        .accessibilityLabel(suggestion.label)
    }
}
