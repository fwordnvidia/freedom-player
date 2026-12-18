import Foundation

/// ASS 内联颜色标签：`\c&HBBGGRR&`、`\1c&HBBGGRR&`、`\alpha&HAA&`。
///
/// **ASS 的颜色是 BGR 顺序，不是 RGB** —— 这是这套格式最容易写错的地方：
/// ```text
/// \c&H0000FF&   →  红  (R=FF, G=00, B=00)
/// \c&HFF0000&   →  蓝  (R=00, G=00, B=FF)
/// ```
/// 看起来像 RGB 的两个十六进制片段，实际第一个字节是蓝。
///
/// `&H` 前缀是 C 风格十六进制字面量，末尾的 `&` 是 ASS 自己的分隔符（可省略）。
/// 长度不足 6 位时按低位对齐（`&HFF&` 等于 `&H0000FF&`）。
enum ASSColor {

    struct RGB: Equatable {
        var r: UInt8
        var g: UInt8
        var b: UInt8
    }

    /// 解析 `&HBBGGRR&` 形式的颜色
    static func parse(_ raw: String) -> RGB? {
        var s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }

        // 去掉 &H 前缀（大小写都见得到）
        if s.hasPrefix("&H") || s.hasPrefix("&h") {
            s = String(s.dropFirst(2))
        } else if s.hasPrefix("H") || s.hasPrefix("h") {
            s = String(s.dropFirst(1))
        } else if s.hasPrefix("&") {
            s = String(s.dropFirst(1))
        }
        // 去掉尾部分隔符
        while s.hasSuffix("&") { s = String(s.dropLast()) }
        guard !s.isEmpty, s.count <= 8 else { return nil }

        // 只认十六进制
        guard s.allSatisfy({ $0.isHexDigit }) else { return nil }

        guard let value = UInt32(s, radix: 16) else { return nil }
        // BGR：低字节是红
        return RGB(
            r: UInt8((value >> 0) & 0xFF),
            g: UInt8((value >> 8) & 0xFF),
            b: UInt8((value >> 16) & 0xFF)
        )
    }

    /// 解析 `\alpha&HAA&`：FF = 完全透明，00 = 完全不透明
    static func parseAlpha(_ raw: String) -> Double? {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("&H") || s.hasPrefix("&h") { s = String(s.dropFirst(2)) }
        while s.hasSuffix("&") { s = String(s.dropLast()) }
        guard !s.isEmpty, s.count <= 2, s.allSatisfy({ $0.isHexDigit }),
              let v = UInt8(s, radix: 16) else { return nil }
        // ASS 的 alpha 是"透明度"：0 = 不透明
        return 1.0 - Double(v) / 255.0
    }

    /// 渲染成 `#RRGGBB`（给 SwiftUI 的 `Color(hex:)` 用）
    static func hexString(_ c: RGB) -> String {
        String(format: "#%02X%02X%02X", c.r, c.g, c.b)
    }
}
