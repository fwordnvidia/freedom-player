// MARK: - 无底盘按钮（海报卡 / 剧集行 / 媒体库卡）

import SwiftUI

struct PosterButtonStyle: ButtonStyle {
    var focusScale: CGFloat = 1.06

    typealias Body = PosterButtonBody

    func makeBody(configuration: ButtonStyleConfiguration) -> PosterButtonBody {
        PosterButtonBody(configuration: configuration, focusScale: focusScale)
    }
}

struct PosterButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let focusScale: CGFloat

    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var targetScale: CGFloat {
        if configuration.isPressed { return 0.97 }
        if reduceMotion { return 1.0 }
        return focused ? focusScale : 1.0
    }

    var body: some View {
        configuration.label
            .scaleEffect(targetScale)
            .shadow(color: .black.opacity(focused ? 0.64 : 0.24),
                    radius: focused ? 32 : 12,
                    y: focused ? 18 : 6)
            .animation(
                reduceMotion ? Theme.Motion.reducedFade : (focused ? Theme.Motion.focusEnter : Theme.Motion.focusExit),
                value: focused
            )
            .animation(Theme.Motion.press, value: configuration.isPressed)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
    }
}
