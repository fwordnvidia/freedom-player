import SwiftUI
import CoreGraphics

// MARK: - 视觉基底

enum Theme {

    // MARK: 颜色（Apple tvOS 26 光学无色水晶玻璃 + 克制语义点缀，零紫底色）

    /// 光学主高亮：高透光晶体白与铂金银
    static let accent = Color.white
    static let accentBright = Color(red: 0.90, green: 0.93, blue: 0.98)
    /// 克制光学冰蓝：仅用于眉标点缀、分集番号等极少数标识
    static let opticalBlue = Color(red: 0.48, green: 0.74, blue: 1.0)
    /// 深色墨迹：用于高光白玻璃主按钮的文字与图标，确保焦点内外高对比可读
    static let glassInk = Color(red: 0.06, green: 0.07, blue: 0.10)

    /// 语义状态色
    static let positive = Color(red: 0.25, green: 0.84, blue: 0.45)
    static let favorite = Color(red: 1.0, green: 0.34, blue: 0.45)
    static let danger = Color(red: 1.0, green: 0.27, blue: 0.23)

    /// 页面底色：深邃影院黑曜石（保留层次与呼吸感）
    static let background = Color(red: 0.031, green: 0.035, blue: 0.047)

    /// 卡片/面板底色
    static let surface = Color.white.opacity(0.06)
    static let surfaceStrong = Color.white.opacity(0.12)

    // 文字三级
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.74)
    static let textTertiary = Color.white.opacity(0.48)

    // MARK: 尺寸

    static let radiusS: CGFloat = 10
    static let radius: CGFloat = 18
    static let radiusL: CGFloat = 26

    static let pageInset = Metrics.pageInset
    static let shelfGap = Metrics.shelfGap

    /// 动效基准（遵循 Apple WWDC Fluid Interfaces：临界阻尼 damping 1.0 无过冲、即时响应、失焦不拖尾）
    enum Motion {
        static let focusEnter: Animation = .spring(response: 0.30, dampingFraction: 1.0)
        static let focusExit: Animation = .easeOut(duration: 0.14)
        static let panel: Animation = .spring(response: 0.30, dampingFraction: 1.0)
        static let press: Animation = .easeOut(duration: 0.09)
        static let reducedFade: Animation = .easeOut(duration: 0.18)
    }

    enum Metrics {
        static let pageInset: CGFloat = 80
        static let shelfGap: CGFloat = 42
        static let rowGap: CGFloat = 28
        static let titleToRow: CGFloat = 18

        static let cardWidth: CGFloat = 236
        static let cardAspect: CGFloat = 1.5
        static let wideCardWidth: CGFloat = 396
        static let wideCardHeight: CGFloat = 222
        static let wideCardCorner: CGFloat = 22

        static let topBarHeight: CGFloat = 74
        static let episodeRowCorner: CGFloat = 24
        static let episodeRowPadding: CGFloat = 18
        static let glassCorner: CGFloat = 22

        static let glassShadowRadius: CGFloat = 26
        static let glassShadowY: CGFloat = 14
        static let focusRingWidth: CGFloat = 2.5
    }

    // MARK: 渐变

    /// 垂直暗角：顶部仅轻量压暗保障浮动 TabBar 清晰，中间保留通透电影画面，底部自然衔接底色
    static var heroScrim: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: background.opacity(0.28), location: 0.0),
                .init(color: .clear, location: 0.18),
                .init(color: .clear, location: 0.52),
                .init(color: background.opacity(0.68), location: 0.78),
                .init(color: background, location: 1.0)
            ],
            startPoint: .top, endPoint: .bottom
        )
    }

    /// 左侧水平渐隐：护住主标题与简介可读性，同时让右侧影视剧照完整透气
    static var heroLeadingScrim: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: background.opacity(0.78), location: 0.0),
                .init(color: background.opacity(0.36), location: 0.38),
                .init(color: .clear, location: 0.68)
            ],
            startPoint: .leading, endPoint: .trailing
        )
    }

    /// 卡片底部压暗，用于托住剩余时长与进度条
    static var cardScrim: LinearGradient {
        LinearGradient(colors: [.clear, .black.opacity(0.78)],
                       startPoint: .center, endPoint: .bottom)
    }
}

/// 非 Hero 页面的柔和氛围光背景：为前置 Liquid Glass 面板提供微弱冷白与光学冰蓝折射光源
struct AmbientBackdrop: View {
    var body: some View {
        ZStack {
            Theme.background
            RadialGradient(
                colors: [Color.white.opacity(0.055), .clear],
                center: UnitPoint(x: 0.22, y: 0.02),
                startRadius: 20,
                endRadius: 900
            )
            RadialGradient(
                colors: [Theme.opticalBlue.opacity(0.045), .clear],
                center: UnitPoint(x: 0.82, y: 0.12),
                startRadius: 20,
                endRadius: 860
            )
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

// MARK: - 焦点环

extension View {
    /// 苹果光学镜面边框：静止呈 1pt 顶光玻璃边缘；获焦呈 2.5pt 锐利高光边框 + 8pt 柔和白辉
    func tvFocusRing(_ focused: Bool, radius: CGFloat = Theme.radius, outset: CGFloat = 2) -> some View {
        let width: CGFloat = focused ? Theme.Metrics.focusRingWidth : 1.0
        let d = outset + width / 2
        return overlay(
            ZStack {
                RoundedRectangle(cornerRadius: radius + d + 4, style: .continuous)
                    .stroke(.white.opacity(focused ? 0.16 : 0), lineWidth: 8)
                    .padding(-(d + 4))
                RoundedRectangle(cornerRadius: radius + d, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: focused
                                ? [.white.opacity(0.95), .white.opacity(0.95)]
                                : [.white.opacity(0.18), .white.opacity(0.04)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: width
                    )
                    .padding(-d)
            }
            .animation(focused ? Theme.Motion.focusEnter : Theme.Motion.focusExit, value: focused)
            .allowsHitTesting(false)
        )
    }
}

// MARK: - 骨架屏

struct Shimmer: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content
                .overlay(
                    GeometryReader { geo in
                        LinearGradient(
                            colors: [.clear, .white.opacity(0.22), .clear],
                            startPoint: .leading, endPoint: .trailing
                        )
                        .frame(width: geo.size.width * 0.55)
                        .offset(x: phase * geo.size.width * 1.6)
                        .blendMode(.plusLighter)
                    }
                    .mask(content)
                    .allowsHitTesting(false)
                )
                .onAppear {
                    withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) {
                        phase = 1
                    }
                }
        }
    }
}

extension View {
    func shimmering() -> some View { modifier(Shimmer()) }
}

// MARK: - BlurHash 占位图

enum BlurHashImage {
    private final class Box: NSObject {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    private static let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 256
        return c
    }()

    static func cached(_ hash: String, width: Int = 32, height: Int = 20) -> CGImage? {
        let key = "\(hash)|\(width)x\(height)" as NSString
        if let hit = cache.object(forKey: key) { return hit.image }
        guard let cg = cgImage(from: hash, width: width, height: height) else { return nil }
        cache.setObject(Box(cg), forKey: key)
        return cg
    }

    static func cgImage(from hash: String, width: Int = 32, height: Int = 20) -> CGImage? {
        guard let decoded = BlurHash.decode(hash, width: width, height: height) else { return nil }
        let data = Data(decoded.rgba)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: decoded.width,
            height: decoded.height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: decoded.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}

// MARK: - 玻璃回退样式（供 tvOS 17–25 使用）

extension View {
    private func glassBody<S: InsettableShape>(
        _ shape: S,
        fill: [Gradient.Stop],
        rim: [Gradient.Stop],
        lineWidth: CGFloat,
        glow: Double,
        halo: Double = 0
    ) -> some View {
        self.background(
            ZStack {
                if halo > 0 {
                    shape.stroke(Color.black.opacity(0.34 * halo), lineWidth: 7)
                }
                shape.fill(
                    LinearGradient(stops: fill, startPoint: .topLeading, endPoint: .bottomTrailing)
                )
                shape
                    .strokeBorder(
                        LinearGradient(stops: rim, startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: lineWidth
                    )
                    .shadow(color: .white.opacity(glow), radius: 10)
                shape.inset(by: lineWidth + 0.8)
                    .strokeBorder(
                        LinearGradient(
                            stops: [
                                .init(color: .white.opacity(0.26), location: 0.0),
                                .init(color: .white.opacity(0.01), location: 0.42),
                                .init(color: .white.opacity(0.00), location: 1.0)
                            ],
                            startPoint: .top, endPoint: .bottom
                        ),
                        lineWidth: 1.6
                    )
                shape.inset(by: lineWidth + 0.8)
                    .strokeBorder(
                        LinearGradient(
                            stops: [
                                .init(color: .black.opacity(0.00), location: 0.0),
                                .init(color: .black.opacity(0.20), location: 1.0)
                            ],
                            startPoint: .top, endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
            }
        )
    }

    func glassPanel(corner: CGFloat = 24, strong: Bool = false) -> some View {
        glassBody(
            RoundedRectangle(cornerRadius: corner, style: .continuous),
            fill: [
                .init(color: .white.opacity(strong ? 0.15 : 0.095), location: 0.0),
                .init(color: .white.opacity(0.022), location: 0.52),
                .init(color: .white.opacity(0.058), location: 1.0)
            ],
            rim: [
                .init(color: .white.opacity(strong ? 0.34 : 0.24), location: 0.0),
                .init(color: .white.opacity(0.05), location: 0.46),
                .init(color: Theme.opticalBlue.opacity(strong ? 0.20 : 0.12), location: 1.0)
            ],
            lineWidth: 1.1,
            glow: strong ? 0.08 : 0.05
        )
    }

    func glassPlate(corner: CGFloat = 28) -> some View {
        glassBody(
            RoundedRectangle(cornerRadius: corner, style: .continuous),
            fill: [
                .init(color: .white.opacity(0.026), location: 0.0),
                .init(color: .white.opacity(0.004), location: 0.55),
                .init(color: .white.opacity(0.012), location: 1.0)
            ],
            rim: [
                .init(color: .white.opacity(0.14), location: 0.0),
                .init(color: .white.opacity(0.012), location: 0.45),
                .init(color: Theme.opticalBlue.opacity(0.09), location: 1.0)
            ],
            lineWidth: 1.0,
            glow: 0.02,
            halo: 1.0
        )
    }

    func glassPill(selected: Bool = false) -> some View {
        glassBody(
            Capsule(),
            fill: [
                .init(color: selected ? .white.opacity(0.28) : .white.opacity(0.095),
                      location: 0.0),
                .init(color: selected ? .white.opacity(0.14) : .white.opacity(0.020),
                      location: 1.0)
            ],
            rim: [
                .init(color: selected ? .white.opacity(0.55) : .white.opacity(0.26),
                      location: 0.0),
                .init(color: selected ? .white.opacity(0.18) : .white.opacity(0.05),
                      location: 0.5),
                .init(color: selected ? Theme.opticalBlue.opacity(0.24)
                                      : Theme.opticalBlue.opacity(0.12), location: 1.0)
            ],
            lineWidth: 1.1,
            glow: 0.06
        )
    }

    func glassEdge(corner: CGFloat = 18) -> some View {
        self.overlay(
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.42), .white.opacity(0.04), .white.opacity(0.22)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.2
                )
        )
    }
}

extension View {
    func goldenPad(_ fontSize: CGFloat) -> some View {
        self
            .padding(.horizontal, fontSize * 0.60)
            .padding(.vertical, fontSize * 0.37)
    }
}

enum Golden {
    static let major: CGFloat = 0.618
    static let minor: CGFloat = 0.382
    static let size: CGFloat = 20
}

extension View {
    /// 二级详情/网格页隐藏顶部 TabBar，避免向上误触顶栏后按返回键直接退出 App
    @ViewBuilder
    func hideTabBarOnPush() -> some View {
        if #available(tvOS 18.0, *) {
            self.toolbarVisibility(.hidden, for: .tabBar)
        } else {
            self.toolbar(.hidden, for: .tabBar)
        }
    }
}

/// 纯代码绘制的 Apple 发布会风格「黄金螺线玉兰」雕塑花徽标（支持从闭合花苞到盛开及微呼吸动效）。
struct GoldenSpiralEmblem: View {
    var bloom: CGFloat = 1.0
    var breath: CGFloat = 0.0
    var isFullScreenBackdrop: Bool = false

    private func clamp01(_ x: CGFloat) -> CGFloat { min(max(x, 0), 1) }

    private func seg(_ value: CGFloat, start: CGFloat, span: CGFloat) -> CGFloat {
        let t = clamp01((value - start) / max(span, 0.001))
        // Smooth quintic ease-out
        return 1.0 - pow(1.0 - t, 4.0)
    }

    private func easeOutBackSoft(_ t: CGFloat, overshoot: CGFloat = 0.35) -> CGFloat {
        let u = clamp01(t) - 1.0
        return 1.0 + u * u * ((overshoot + 1.0) * u + overshoot)
    }

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let s = min(w, h) / (isFullScreenBackdrop ? 1080.0 : 120.0)
            let center = CGPoint(x: w * 0.5, y: h * (isFullScreenBackdrop ? 0.535 : 0.54))
            let baseR = isFullScreenBackdrop ? min(w, h) * 0.222 : min(w, h) * 0.34
            let R = baseR * (1.0 + breath * 0.014)
            let goldenAngle: CGFloat = .pi * (3.0 - sqrt(5.0))
            let spiralDecay: CGFloat = (2.0 / .pi) * log((1.0 + sqrt(5.0)) / 2.0)

            // 1. 暖黑曜石画廊背板 + 柔焦暖金背光
            let spotProgress = 0.35 + 0.65 * seg(bloom, start: 0.0, span: 0.45)
            ctx.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 0.13 * spotProgress, green: 0.095 * spotProgress, blue: 0.102 * spotProgress),
                        Color(red: 0.055, green: 0.045, blue: 0.052),
                        Color(red: 0.018, green: 0.015, blue: 0.020)
                    ]),
                    center: center,
                    startRadius: 0,
                    endRadius: max(w, h) * (isFullScreenBackdrop ? 0.62 : 0.72)
                )
            )

            // 中心暖蜂蜜金氛围光晕（随盛开渐亮）
            let auraAlpha = (0.08 + 0.14 * seg(bloom, start: 0.10, span: 0.55)) * (1.0 + breath * 0.08)
            ctx.fill(
                Path(ellipseIn: CGRect(x: center.x - R * 1.65, y: center.y - R * 1.65, width: R * 3.3, height: R * 3.3)),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 0.98, green: 0.70, blue: 0.28).opacity(auraAlpha),
                        Color(red: 0.84, green: 0.46, blue: 0.36).opacity(auraAlpha * 0.40),
                        .clear
                    ]),
                    center: center,
                    startRadius: 0,
                    endRadius: R * 1.65
                )
            )

            // 背景黄金对数螺线构图细线
            let guideAlpha = (isFullScreenBackdrop ? 0.065 : 0.04) * seg(bloom, start: 0.15, span: 0.65)
            if guideAlpha > 0.005 {
                var hair = Path()
                let hr0 = R * 1.32
                for i in 0...180 {
                    let u = CGFloat(i) / 180.0
                    let t = u * 2.6 * 2.0 * .pi
                    let r = hr0 * exp(-spiralDecay * t)
                    let th = -(.pi * 1.10) + t
                    let pt = CGPoint(x: center.x + r * cos(th), y: center.y + r * sin(th))
                    if i == 0 { hair.move(to: pt) } else { hair.addLine(to: pt) }
                }
                ctx.stroke(hair, with: .color(Color(red: 1.0, green: 0.92, blue: 0.80).opacity(guideAlpha)),
                           style: StrokeStyle(lineWidth: max(0.8, 1.3 * s), lineCap: .round))
            }

            func silkPetalPath(origin: CGPoint, angle: CGFloat, length L: CGFloat, width W: CGFloat, curl: CGFloat) -> Path {
                var p = Path()
                let base = CGPoint(x: -L * 0.06, y: 0)
                let tip = CGPoint(x: L, y: curl * W * 0.10)
                p.move(to: base)
                p.addCurve(to: tip,
                           control1: CGPoint(x: L * 0.24, y: curl * W * 1.06),
                           control2: CGPoint(x: L * 0.88, y: curl * W * 0.96))
                p.addCurve(to: base,
                           control1: CGPoint(x: L * 0.96, y: -curl * W * 0.58),
                           control2: CGPoint(x: L * 0.28, y: -curl * W * 0.72))
                p.closeSubpath()
                return p.applying(CGAffineTransform(translationX: origin.x, y: origin.y).rotated(by: angle))
            }

            func botanicalPlumePath(origin: CGPoint, angle: CGFloat, length L: CGFloat, width W: CGFloat, bend: CGFloat) -> Path {
                var p = Path()
                let base = CGPoint.zero
                let tip = CGPoint(x: L, y: bend * W * 1.05)
                p.move(to: base)
                p.addCurve(to: tip,
                           control1: CGPoint(x: L * 0.25, y: W * (1.02 + bend * 0.25)),
                           control2: CGPoint(x: L * 0.88, y: W * (0.90 + bend * 0.90)))
                p.addCurve(to: base,
                           control1: CGPoint(x: L * 0.94, y: W * (-0.18 + bend * 0.90)),
                           control2: CGPoint(x: L * 0.30, y: -W * 0.44))
                p.closeSubpath()
                return p.applying(CGAffineTransform(translationX: origin.x, y: origin.y).rotated(by: angle))
            }

            // 2. 迈阿密风情环绕植物彩叶（花萼外层从闭合花苞内舒展）
            let accents: [(CGFloat, CGFloat, CGFloat, Color, Color, CGFloat)] = [
                (-.pi * 1.18, 0.76, 0.94, Color(red: 0.96, green: 0.48, blue: 0.42), Color(red: 1.0, green: 0.80, blue: 0.58), 0.14),
                (-.pi * 0.76, -0.72, 0.92, Color(red: 0.40, green: 0.58, blue: 0.98), Color(red: 0.76, green: 0.89, blue: 1.0), 0.18),
                (.pi * 0.26, 0.70, 0.92, Color(red: 0.24, green: 0.72, blue: 0.74), Color(red: 0.76, green: 0.95, blue: 0.92), 0.22),
                (-.pi * 0.22, -0.66, 0.88, Color(red: 0.86, green: 0.44, blue: 0.62), Color(red: 1.0, green: 0.82, blue: 0.76), 0.26)
            ]
            for (idx, (ang, bend, lenMult, c1, c2, st)) in accents.enumerated() {
                let rawP = seg(bloom, start: st, span: 0.46)
                let p = easeOutBackSoft(rawP, overshoot: 0.22)
                let curLen = R * lenMult * (0.12 + 0.88 * p)
                let curW = R * 0.28 * (0.28 + 0.72 * p)
                let spreadAng = ang + (idx % 2 == 0 ? 1.0 : -1.0) * (1.0 - p) * 0.32 + breath * 0.015
                let org = CGPoint(x: center.x + R * (0.04 + 0.22 * p) * cos(spreadAng),
                                  y: center.y + R * (0.04 + 0.22 * p) * sin(spreadAng))
                let path = botanicalPlumePath(origin: org, angle: spreadAng, length: curLen, width: curW, bend: bend * p)
                if rawP > 0.001 {
                    ctx.fill(
                        path,
                        with: .linearGradient(
                            Gradient(colors: [c1.opacity(min(1.0, rawP * 2.5)), c2.opacity(min(1.0, rawP * 2.5))]),
                            startPoint: org,
                            endPoint: CGPoint(x: org.x + curLen * cos(spreadAng), y: org.y + curLen * sin(spreadAng))
                        )
                    )
                }
            }

            // 左下角黄金螺线花苞细丝（随外花萼同步生长）
            let tendrilP = seg(bloom, start: 0.22, span: 0.56)
            if tendrilP > 0.02 {
                var tp = Path()
                let totalT = 0.42 * 2.0 * .pi * tendrilP
                var lastPt: CGPoint?
                for i in 0...48 {
                    let t = (CGFloat(i) / 48.0) * totalT
                    let r = R * 1.04 * exp(-spiralDecay * 0.72 * t)
                    let th = -(.pi * 1.12) + t
                    let pt = CGPoint(x: center.x + r * cos(th), y: center.y + r * sin(th))
                    if i == 0 { tp.move(to: pt) } else { tp.addLine(to: pt) }
                    if i == 0 { lastPt = pt }
                }
                ctx.stroke(tp, with: .color(Color(red: 0.96, green: 0.74, blue: 0.44).opacity(0.68 * tendrilP)),
                           style: StrokeStyle(lineWidth: max(1.0, 2.4 * s), lineCap: .round))
                if let tip = lastPt {
                    let br = max(1.8, 4.8 * s) * tendrilP
                    ctx.fill(Path(ellipseIn: CGRect(x: tip.x - br, y: tip.y - br, width: br * 2, height: br * 2)),
                             with: .color(Color(red: 1.0, green: 0.85, blue: 0.48).opacity(0.92 * tendrilP)))
                }
            }

            // 3. 黄金角（137.508°）排列的 14 片象牙白-暖金玉兰丝绸花瓣：由外向内层层舒展盛开
            for n in stride(from: 13, through: 0, by: -1) {
                let fn = CGFloat(n)
                let tierNorm = fn / 13.0 // 1 = outermost, 0 = innermost
                // Outer petals open slightly earlier (~0.06), inner crown follows organically (~0.36)
                let startAt = 0.06 + (1.0 - tierNorm) * 0.30
                let openP = easeOutBackSoft(seg(bloom, start: startAt, span: 0.54), overshoot: 0.22)

                let baseAng = -(fn * goldenAngle + 0.45)
                // Tight bud wraps inward by ~1.10 rad and unwinds gracefully as it blooms
                let twistOffset = (1.0 - openP) * lerpLike(0.75, 1.25, 1.0 - tierNorm)
                let ang = baseAng + twistOffset - 0.14 - breath * 0.012 * (tierNorm - 0.3)

                let radialOff = R * (0.015 + (0.025 + 0.185 * tierNorm) * openP)
                let org = CGPoint(x: center.x + radialOff * cos(ang), y: center.y + radialOff * sin(ang))

                let fullL = R * (0.34 + 0.58 * tierNorm)
                let fullW = R * (0.24 + 0.30 * tierNorm)
                let curL = fullL * (0.28 + 0.72 * openP)
                let curW = fullW * (0.42 + 0.58 * openP)

                let path = silkPetalPath(origin: org, angle: ang, length: curL, width: curW, curl: (n % 2 == 0) ? 1 : -1)

                // 花瓣投影与柔光
                var shaded = ctx
                shaded.addFilter(.shadow(color: .black.opacity(0.32 + 0.16 * openP), radius: max(4, 16 * s), x: -1.5 * s, y: 6 * s))

                let throat = Color(red: 0.98, green: 0.62 + tierNorm * 0.12, blue: 0.16 + tierNorm * 0.26)
                let belly = Color(red: 0.98, green: 0.96, blue: 0.93)
                let rim = Color.white
                shaded.fill(
                    path,
                    with: .radialGradient(
                        Gradient(stops: [
                            .init(color: throat, location: 0.0),
                            .init(color: belly, location: 0.54),
                            .init(color: rim, location: 1.0)
                        ]),
                        center: CGPoint(x: org.x + curL * 0.08 * cos(ang), y: org.y + curL * 0.08 * sin(ang)),
                        startRadius: 0,
                        endRadius: max(8, curL * 0.95)
                    )
                )

                // 微弱丝绸冷调侧缘阴影，让叠压层次分明
                ctx.stroke(path, with: .color(Color(red: 0.52, green: 0.60, blue: 0.74).opacity(0.22 * openP)),
                           style: StrokeStyle(lineWidth: max(0.5, 1.0 * s)))
            }

            // 4. 黄金角花蕊细丝与暖金蜜滴（盛开中后期伸展出来）
            let stamenP = seg(bloom, start: 0.52, span: 0.36)
            if stamenP > 0.01 {
                for k in 0..<6 {
                    let fk = CGFloat(k)
                    let ang = -(fk * goldenAngle + 0.8)
                    let reach = R * (0.11 + 0.13 * (fk / 5.0)) * stamenP
                    let endPt = CGPoint(x: center.x + reach * cos(ang), y: center.y + reach * sin(ang))
                    let ctrl = CGPoint(x: center.x + reach * 0.56 * cos(ang + 0.38),
                                       y: center.y + reach * 0.56 * sin(ang + 0.38))
                    var sp = Path()
                    sp.move(to: center)
                    sp.addQuadCurve(to: endPt, control: ctrl)
                    ctx.stroke(sp, with: .color(Color(red: 0.96, green: 0.68, blue: 0.22).opacity(0.84 * stamenP)),
                               style: StrokeStyle(lineWidth: max(0.7, 1.45 * s), lineCap: .round))
                    let dr = max(1.4, (3.2 + 1.4 * (fk / 5.0)) * s) * stamenP
                    ctx.fill(Path(ellipseIn: CGRect(x: endPt.x - dr, y: endPt.y - dr, width: dr * 2, height: dr * 2)),
                             with: .color(Color(red: 0.98, green: 0.74, blue: 0.22).opacity(0.98 * stamenP)))
                }
            }

            // 中心暖金花心明珠
            let coreR = max(2.0, 6.2 * s) * (0.45 + 0.55 * seg(bloom, start: 0.15, span: 0.45))
            ctx.fill(
                Path(ellipseIn: CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2)),
                with: .color(Color(red: 1.0, green: 0.94, blue: 0.72))
            )

            // 5. 右上方逸片：从花冠上缘轻盈飘浮升起至悬停姿态
            let floatP = easeOutBackSoft(seg(bloom, start: 0.52, span: 0.46), overshoot: 0.30)
            if floatP > 0.01 {
                let startOrigin = CGPoint(x: center.x + R * 0.04, y: center.y - R * 0.24)
                let targetOrigin = CGPoint(x: center.x + R * 0.14, y: center.y - R * (1.02 + breath * 0.035))
                let floatOrg = CGPoint(
                    x: startOrigin.x + (targetOrigin.x - startOrigin.x) * floatP,
                    y: startOrigin.y + (targetOrigin.y - startOrigin.y) * floatP
                )
                let floatAng = -0.76 - (1.0 - floatP) * 0.52 + breath * 0.035
                let floatL = R * 0.38 * (0.28 + 0.72 * floatP)
                let floatW = R * 0.19 * (0.35 + 0.65 * floatP)
                let floatPPath = silkPetalPath(origin: floatOrg, angle: floatAng, length: floatL, width: floatW, curl: -1)
                var shadedFloat = ctx
                shadedFloat.addFilter(.shadow(color: .black.opacity(0.36 * floatP), radius: max(4, 14 * s), x: 0, y: 6 * s))
                shadedFloat.fill(
                    floatPPath,
                    with: .radialGradient(
                        Gradient(colors: [Color(red: 0.98, green: 0.76, blue: 0.42), .white]),
                        center: floatOrg, startRadius: 0, endRadius: max(6, floatL)
                    )
                )
            }
        }
    }

    private func lerpLike(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * clamp01(t)
    }
}

/// 带动效容器的盛开玉兰背景：从花苞在 ~2.4 秒内柔顺盛开并无缝转为缓慢呼吸态；遵守系统减弱动态设置。
struct AnimatedGoldenSpiralBlossom: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appearTime = Date()

    private var bloomOverride: CGFloat? {
        guard AppEnvironment.mockMode,
              let raw = ProcessInfo.processInfo.environment["TVPLAYER_MOCK_BLOOM"],
              let val = Double(raw) else { return nil }
        return min(max(CGFloat(val), 0.0), 1.0)
    }

    var body: some View {
        if let fixed = bloomOverride {
            GoldenSpiralEmblem(bloom: fixed, breath: 0, isFullScreenBackdrop: true)
        } else if reduceMotion {
            GoldenSpiralEmblem(bloom: 1.0, breath: 0, isFullScreenBackdrop: true)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
                let elapsed = max(0.0, context.date.timeIntervalSince(appearTime))
                let bloomDuration = 2.45
                let bloom = min(1.0, elapsed / bloomDuration)
                let breathPhase = max(0.0, elapsed - bloomDuration) * (.pi * 2.0 / 7.5)
                let breathFade = min(1.0, max(0.0, elapsed - bloomDuration * 0.85) / 0.8)
                let breath = sin(breathPhase) * breathFade
                GoldenSpiralEmblem(bloom: bloom, breath: breath, isFullScreenBackdrop: true)
            }
            .onAppear {
                appearTime = Date()
            }
        }
    }
}
