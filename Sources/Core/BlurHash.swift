import Foundation

/// BlurHash 解码器（纯计算，不依赖 UIKit/CoreGraphics）。
///
/// Jellyfin 会给每个条目返回 `ImageBlurHashes`（形如 `LEHV6nWB2yk8pyo0adR*.7kCMdnj`），
/// 那是服务端在扫描时算好的「极度压缩的缩略图」。客户端把它解码成一张 8×8 或 32×32 的
/// 模糊图当占位，就能避免「黑块 → 突然出现」的跳变 —— Swiftfin 用的就是这个。
///
/// 规范：https://github.com/woltapp/blurhash
///   · 第 1 个字符：`(numY - 1) * 9 + (numX - 1)`
///   · 第 2 个字符：quantisedMaxACComponent
///   · 第 3–4 字符：DC 分量（sRGB 线性化后的 r,g,b 打包成 18 位）
///   · 之后：AC 分量，按 `i + j * numX` 顺序
///
/// 这里只做解码到 RGBA 字节，不生成图片 —— 于是能在 Linux 上断言像素值。
enum BlurHash {

    /// 83 进制字符表（与规范一致，注意最后几个是标点）
    static let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz#$%*+,-.:;=?@[]^_{|}~")

    struct Decoded: Equatable {
        let width: Int
        let height: Int
        /// RGBA，长度 = width * height * 4
        let rgba: [UInt8]
    }

    struct Components: Equatable {
        let numX: Int
        let numY: Int
        let maxAC: Double
        let dc: (Double, Double, Double)
        /// 每个 AC 分量的 (r, g, b)
        let ac: [(Double, Double, Double)]

        static func == (lhs: Components, rhs: Components) -> Bool {
            guard lhs.numX == rhs.numX, lhs.numY == rhs.numY, lhs.maxAC == rhs.maxAC,
                  lhs.dc == rhs.dc, lhs.ac.count == rhs.ac.count else { return false }
            for (a, b) in zip(lhs.ac, rhs.ac) where a != b { return false }
            return true
        }
    }

    // MARK: - Base83

    static func base83(_ s: ArraySlice<Character>) -> Int? {
        var value = 0
        for ch in s {
            guard let idx = alphabet.firstIndex(of: ch) else { return nil }
            value = value * 83 + idx
        }
        return value
    }

    /// 把走查表换成下标表，查表 O(1)（长 hash 上 83 次线性查找会很慢）
    private static let indexTable: [Character: Int] = {
        var t: [Character: Int] = [:]
        for (i, c) in alphabet.enumerated() { t[c] = i }
        return t
    }()

    static func base83Fast(_ s: ArraySlice<Character>) -> Int? {
        var value = 0
        for ch in s {
            guard let idx = indexTable[ch] else { return nil }
            value = value * 83 + idx
        }
        return value
    }

    // MARK: - 分量解析

    static func components(_ hash: String) -> Components? {
        let chars = Array(hash)
        guard chars.count >= 6 else { return nil }

        guard let sizeFlag = base83Fast(chars[0..<1]) else { return nil }
        let numY = sizeFlag / 9 + 1
        let numX = sizeFlag % 9 + 1
        guard (1...9).contains(numX), (1...9).contains(numY) else { return nil }
        // 注意：规范只要求 numX、numY 各自在 1…9，**没有乘积累计上限**。
        // 一开始我多写了个 `numX * numY <= 9`，结果经典示例 `LEHV6nWB…`（4×3）直接解不出来。


        guard let quantised = base83Fast(chars[1..<2]) else { return nil }
        let maxAC = Double(quantised + 1) / 166.0

        guard let dcValue = base83Fast(chars[2..<4]) else { return nil }
        let dc = (
            sRGB(Double((dcValue >> 16) & 255) / 255),
            sRGB(Double((dcValue >> 8) & 255) / 255),
            sRGB(Double(dcValue & 255) / 255)
        )

        var ac: [(Double, Double, Double)] = []
        ac.reserveCapacity(numX * numY)
        var i = 4
        for _ in 0..<(numX * numY - 1) {
            guard i + 1 < chars.count else { return nil }
            guard let value = base83Fast(chars[i..<(i + 2)]) else { return nil }
            let quantR = value / (19 * 19)
            let quantG = (value / 19) % 19
            let quantB = value % 19
            ac.append((
                signPow((Double(quantR) - 9) / 9, 2) * maxAC,
                signPow((Double(quantG) - 9) / 9, 2) * maxAC,
                signPow((Double(quantB) - 9) / 9, 2) * maxAC
            ))
            i += 2
        }

        return Components(numX: numX, numY: numY, maxAC: maxAC, dc: dc, ac: ac)
    }

    // MARK: - 解码

    static func decode(_ hash: String, width: Int, height: Int) -> Decoded? {
        guard width > 0, height > 0, width <= 256, height <= 256 else { return nil }
        guard let c = components(hash) else { return nil }

        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                var r = 0.0, g = 0.0, b = 0.0
                for j in 0..<c.numY {
                    for i in 0..<c.numX {
                        let basis = cos(Double.pi * Double(i) * Double(x) / Double(width))
                                  * cos(Double.pi * Double(j) * Double(y) / Double(height))
                        let idx = i + j * c.numX
                        if idx == 0 {
                            r += c.dc.0 * basis
                            g += c.dc.1 * basis
                            b += c.dc.2 * basis
                        } else {
                            let comp = c.ac[idx - 1]
                            r += comp.0 * basis
                            g += comp.1 * basis
                            b += comp.2 * basis
                        }
                    }
                }
                let o = (y * width + x) * 4
                rgba[o] = linearToSRGB(r)
                rgba[o + 1] = linearToSRGB(g)
                rgba[o + 2] = linearToSRGB(b)
                rgba[o + 3] = 255
            }
        }
        return Decoded(width: width, height: height, rgba: rgba)
    }

    // MARK: - 平均色

    /// 解码成 1×1 得到的颜色，就是整张图的平均色。
    /// UI 上拿它当占位底色（比全黑温和得多，也比渲染完整 blurhash 便宜）。
    static func averageColor(_ hash: String) -> (r: UInt8, g: UInt8, b: UInt8)? {
        guard let d = decode(hash, width: 1, height: 1), d.rgba.count >= 3 else { return nil }
        return (d.rgba[0], d.rgba[1], d.rgba[2])
    }

    /// 0…1 的浮点版本，直接喂给 SwiftUI 的 `Color(red:green:blue:)`
    static func averageColorUnit(_ hash: String) -> (r: Double, g: Double, b: Double)? {
        guard let c = averageColor(hash) else { return nil }
        return (Double(c.r) / 255, Double(c.g) / 255, Double(c.b) / 255)
    }
    // MARK: - 色彩空间

    static func sRGB(_ v: Double) -> Double {
        let v = max(0, min(1, v))
        if v <= 0.04045 { return v / 12.92 }
        return pow((v + 0.055) / 1.055, 2.4)
    }

    static func linearToSRGB(_ v: Double) -> UInt8 {
        let v = max(0, min(1, v))
        let s = v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
        return UInt8(max(0, min(255, (s * 255).rounded())))
    }

    static func signPow(_ v: Double, _ exp: Double) -> Double {
        v < 0 ? -pow(-v, exp) : pow(v, exp)
    }
}
