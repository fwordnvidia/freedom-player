// MARK: - Liquid Glass 按钮与容器原语
//
// tvOS 26+ 使用原生 `.buttonStyle(.glass)` / `.buttonStyle(.glassProminent)` 与 `.glassEffect(...)`，
// 同时保留 `TVGlassButtonStyle` 作为 tvOS 17–25 回退样式（避免与 `SwiftUI.GlassButtonStyle` 重名遮蔽）。
// 遵循 apple-design 无障碍与材质原则：响应 `accessibilityReduceTransparency`、`colorSchemeContrast`
// 与 `accessibilityReduceMotion`。

import SwiftUI

struct TVGlassButtonStyle: ButtonStyle {
    var prominent: Bool = false
    var selected: Bool = false
    var corner: CGFloat = 18
    var flat: Bool = false
    var pad: CGFloat? = nil

    typealias Body = TVGlassButtonBody

    func makeBody(configuration: ButtonStyleConfiguration) -> TVGlassButtonBody {
        TVGlassButtonBody(configuration: configuration, style: self)
    }
}

struct TVGlassButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let style: TVGlassButtonStyle

    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: style.corner, style: .continuous)
    }

    private var active: Bool { style.prominent || style.selected }

    private var targetScale: CGFloat {
        if configuration.isPressed { return 0.97 }
        if reduceMotion { return 1.0 }
        return focused ? 1.05 : 1.0
    }

    var body: some View {
        let lift = focused ? 1.0 : 0.0
        let highContrast = reduceTransparency || contrast == .increased
        let top: Color = active
            ? Color.white.opacity(highContrast ? 0.96 : (0.76 + 0.16 * lift))
            : (highContrast ? Color(red: 0.16, green: 0.16, blue: 0.22).opacity(0.95) : .white.opacity(0.12 + 0.10 * lift))
        let bottom: Color = active
            ? Color(red: 0.88, green: 0.91, blue: 0.96).opacity(highContrast ? 0.92 : (0.64 + 0.18 * lift))
            : (highContrast ? Color(red: 0.11, green: 0.11, blue: 0.16).opacity(0.95) : .white.opacity(0.05 + 0.05 * lift))

        configuration.label
            .goldenPadIf(style.pad ?? (style.flat ? nil : 18))
            .foregroundStyle(active ? Theme.glassInk : Theme.textPrimary)
            .background(
                ZStack {
                    if style.flat {
                        shape.fill(.white.opacity(0.12 * lift))
                    } else {
                        shape.fill(
                            LinearGradient(colors: [top, bottom],
                                           startPoint: .top, endPoint: .bottom)
                        )
                        shape.strokeBorder(
                            LinearGradient(
                                stops: [
                                    .init(color: .white.opacity(highContrast ? 0.65 : (0.28 + 0.34 * lift)), location: 0.0),
                                    .init(color: .white.opacity(highContrast ? 0.28 : 0.08), location: 0.52),
                                    .init(color: .white.opacity(0.18 + 0.20 * lift), location: 1.0)
                                ],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            ),
                            lineWidth: focused ? 2.0 : (highContrast ? 1.5 : 1.0)
                        )
                        if !highContrast {
                            shape.inset(by: 1.4)
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [.white.opacity(0.22 + 0.18 * lift), .clear],
                                        startPoint: .top, endPoint: .bottom
                                    ),
                                    lineWidth: 0.9
                                )
                        }
                    }
                }
            )
            .clipShape(shape)
            .scaleEffect(targetScale)
            .shadow(color: .white.opacity(0.08 * lift), radius: 10)
            .shadow(color: .black.opacity(0.22 + 0.24 * lift), radius: 14, y: 6)
            .animation(
                reduceMotion ? Theme.Motion.reducedFade : (focused ? Theme.Motion.focusEnter : Theme.Motion.focusExit),
                value: focused
            )
            .animation(Theme.Motion.press, value: configuration.isPressed)
            .opacity(configuration.isPressed ? 0.85 : 1.0)
    }
}

private extension View {
    @ViewBuilder
    func goldenPadIf(_ size: CGFloat?) -> some View {
        if let size { goldenPad(size) } else { self }
    }
}

/// Liquid Glass 编组容器：tvOS 26+ 使用原生 `GlassEffectContainer` 融合相邻玻璃折射
struct TVGlassContainer<Content: View>: View {
    var spacing: CGFloat? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(tvOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

private struct TVGlassSurfaceModifier: ViewModifier {
    let corner: CGFloat
    let tint: Color?
    let interactive: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .fill(Color(red: 0.11, green: 0.12, blue: 0.15).opacity(0.95))
                        .overlay(
                            RoundedRectangle(cornerRadius: corner, style: .continuous)
                                .fill(tint ?? .clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: corner, style: .continuous)
                                .strokeBorder(.white.opacity(contrast == .increased ? 0.42 : 0.22), lineWidth: 1.5)
                        )
                )
        } else if #available(tvOS 26.0, *) {
            let base = tint.map { Glass.regular.tint($0) } ?? Glass.regular
            content
                .glassEffect(base.interactive(interactive),
                             in: RoundedRectangle(cornerRadius: corner, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.20), .white.opacity(0.03), .white.opacity(0.08)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.8
                        )
                        .allowsHitTesting(false)
                )
        } else {
            content.glassPanel(corner: corner)
        }
    }
}

private struct TVGlassCapsuleModifier: ViewModifier {
    let selected: Bool
    let tint: Color?
    let interactive: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        if reduceTransparency {
            let fillColor = tint
                ?? (selected ? Color.white.opacity(0.28) : Color(red: 0.14, green: 0.15, blue: 0.19).opacity(0.95))
            content
                .background(
                    Capsule()
                        .fill(fillColor)
                        .overlay(
                            Capsule()
                                .strokeBorder(.white.opacity(contrast == .increased ? 0.48 : 0.24), lineWidth: 1.4)
                        )
                )
        } else if #available(tvOS 26.0, *) {
            let g = tint.map { Glass.regular.tint($0) }
                ?? (selected ? Glass.regular.tint(.white.opacity(0.24)) : Glass.regular)
            content.glassEffect(g.interactive(interactive), in: Capsule())
        } else {
            content.glassPill(selected: selected)
        }
    }
}

private struct TVGlassCircleModifier: ViewModifier {
    let prominent: Bool
    let interactive: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(
                    Circle()
                        .fill(prominent ? Color.white.opacity(0.28) : Color(red: 0.14, green: 0.15, blue: 0.19).opacity(0.95))
                        .overlay(
                            Circle()
                                .strokeBorder(.white.opacity(contrast == .increased ? 0.50 : 0.26), lineWidth: 1.5)
                        )
                )
        } else if #available(tvOS 26.0, *) {
            let base = prominent ? Glass.regular.tint(.white.opacity(0.26)) : Glass.regular
            content.glassEffect(base.interactive(interactive), in: Circle())
        } else {
            content.background(
                ZStack {
                    Circle().fill(
                        LinearGradient(
                            colors: [
                                prominent ? .white.opacity(0.28) : .white.opacity(0.14),
                                prominent ? .white.opacity(0.14) : .white.opacity(0.05)
                            ],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
                    Circle().strokeBorder(.white.opacity(0.28), lineWidth: 1.2)
                }
            )
        }
    }
}

extension View {
    /// 统一玻璃按钮：tvOS 26+ 使用无色光学 `.glass` 与高对比水晶 `.glassProminent`
    @ViewBuilder
    func tvGlassButton(prominent: Bool = false, corner: CGFloat = 18, pad: CGFloat? = nil) -> some View {
        if #available(tvOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
                    .tint(.white)
                    .foregroundStyle(Theme.glassInk)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            self.buttonStyle(TVGlassButtonStyle(prominent: prominent, corner: corner, pad: pad))
        }
    }

    /// 矩形玻璃容器面板：支持 Reduce Transparency 无障碍降级
    func tvGlassSurface(corner: CGFloat = 24, tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(TVGlassSurfaceModifier(corner: corner, tint: tint, interactive: interactive))
    }

    /// 胶囊玻璃徽章 / 操作胶囊：支持 Reduce Transparency 无障碍降级
    func tvGlassCapsule(selected: Bool = false, tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(TVGlassCapsuleModifier(selected: selected, tint: tint, interactive: interactive))
    }

    /// 圆形玻璃控件：支持 Reduce Transparency 无障碍降级
    func tvGlassCircle(prominent: Bool = false, interactive: Bool = false) -> some View {
        modifier(TVGlassCircleModifier(prominent: prominent, interactive: interactive))
    }
}
