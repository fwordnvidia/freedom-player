import SwiftUI

// 渲染层：依赖 SwiftUI，只能在 Apple 平台编译。
// 解析逻辑全部在 SubtitleParser.swift（纯 Foundation，可在 Linux 上单测）。

struct SubtitleStyle: Equatable {
    var fontScale: Double = 1.0
    var outlineWidth: CGFloat = 2.5
    var backgroundOpacity: Double = 0.0   // 默认不要黑框：字幕直接压在画面上
    var bottomInset: CGFloat = 40      // 90 → 60 → 40：用户每轮都说还远，按 1/3 递减
    /// 歌词与对白之间留的缝 = 半个字幕行高
    var lyricGap: CGFloat { 32 * fontScale * 0.5 }
    var bold: Bool = true

    static let `default` = SubtitleStyle()

    var font: Font {
        .system(size: 32 * fontScale, weight: bold ? .bold : .regular)
    }
}

struct SubtitleOverlay: View {

    /// 文字 + 位置 + 透明度，全部来自 CuePayload（\pos / \move / \fad 已算好）
    let payload: CuePayload?
    let style: SubtitleStyle

    var body: some View {
        GeometryReader { geo in
            if let payload, !payload.text.isEmpty {
                if let p = payload.position {
                    // \pos / \move：按归一化坐标绝对定位，锚点跟着 \an 走
                    let anchor = CueLayoutEngine.anchor(for: payload.alignment)
                    textBody(payload.text)
                        .frame(maxWidth: geo.size.width * 0.86)
                        .position(x: geo.size.width * p.x, y: geo.size.height * p.y)
                        .offset(x: -(0.5 - anchor.x) * geo.size.width * 0.86 * 0.5,
                                y: -(0.5 - anchor.y) * 40)
                        .opacity(payload.opacity)
                } else if payload.isLyric && payload.alignment < 7 {
                    // 歌词**不再置顶**。
                    //
                    // 原来的规则是"歌词距顶部 = 歌词块高度 × φ"，前提是歌词识别准确。
                    // 实际上字幕识别不可能 100%：被误判成歌词的对白会整句跳到屏幕顶端，
                    // 用户为此反馈了三次（"正常对话字幕也会出现在顶部，一会又在底部"）。
                    // 现在放弃置顶：歌词和对白都在底部，只差半个字行高 ——
                    // 两者同时出现时中间自然留出半行缝，误判也不会让画面跳。
                    VStack(spacing: 0) {
                        Spacer()
                        textBody(payload.text)
                            .frame(maxWidth: geo.size.width * 0.86)
                            .padding(.bottom, style.bottomInset + style.lyricGap)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(payload.opacity)
                } else {
                    // 没有绝对坐标：按对齐分成上 / 中 / 下三档
                    VStack(spacing: 0) {
                        if payload.alignment >= 7 {
                            textBody(payload.text)
                                .frame(maxWidth: geo.size.width * 0.86)
                                .padding(.top, style.bottomInset)
                            Spacer()
                        } else if payload.alignment >= 4 {
                            Spacer()
                            textBody(payload.text)
                                .frame(maxWidth: geo.size.width * 0.86)
                            Spacer()
                        } else {
                            Spacer()
                            textBody(payload.text)
                                .frame(maxWidth: geo.size.width * 0.86)
                                .padding(.bottom, style.bottomInset)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(payload.opacity)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func textBody(_ text: String) -> some View {
        Text(text)
            .font(style.font)
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 28)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(.black.opacity(style.backgroundOpacity))
            )
            // 四向暗影模拟描边，比 stroke 更接近视频字幕观感
            .shadow(color: .black.opacity(0.95), radius: 0.5, x: style.outlineWidth, y: 0)
            .shadow(color: .black.opacity(0.95), radius: 0.5, x: -style.outlineWidth, y: 0)
            .shadow(color: .black.opacity(0.95), radius: 0.5, x: 0, y: style.outlineWidth)
            .shadow(color: .black.opacity(0.95), radius: 0.5, x: 0, y: -style.outlineWidth)
    }
}
