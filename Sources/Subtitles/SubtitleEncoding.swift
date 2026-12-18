import Foundation

/// 字幕文件的字节编码。
///
/// 现实情况：从字幕站下的 `.srt` 有一半不是 UTF-8。老片源 / 国内压制的多是
/// GB18030（GBK 的超集），直接 `String(data:encoding:.utf8)` 会返回 nil，
/// 上层再一 `guard let` —— 整条字幕静默消失，用户只看到「字幕加载失败」。
///
/// 这里按 BOM → 无 BOM 的 UTF-16 → UTF-8 合法性 → GB18030 字节特征 的顺序判，
/// 判完再解码；判错也只会退化成 lossy（带 U+FFFD），绝不返回空串。
enum SubtitleTextEncoding: String, CaseIterable {
    case utf8
    case utf16LE
    case utf16BE
    case gb18030
    case big5
    case windows1252

    var displayName: String {
        switch self {
        case .utf8:        return "UTF-8"
        case .utf16LE:     return "UTF-16 LE"
        case .utf16BE:     return "UTF-16 BE"
        case .gb18030:     return "GB18030"
        case .big5:        return "Big5"
        case .windows1252: return "Windows-1252"
        }
    }

    /// 给 UI 用的顺序：UTF-8 打头，其余按中文用户的实际概率排。
    /// Big5 不在自动探测里（双字节结构跟 GB18030 太像，硬判会出错），
    /// 只在「字幕是乱码」的时候让用户手动指定。
    static let manualOptions: [SubtitleTextEncoding] =
        [.utf8, .gb18030, .big5, .utf16LE, .utf16BE, .windows1252]
}

enum SubtitleEncoding {

    // MARK: - 探测

    static func detect(_ data: Data) -> SubtitleTextEncoding {
        let bytes = [UInt8](data.prefix(64 * 1024))
        if bytes.isEmpty { return .utf8 }

        // 1. BOM（最可靠，直接定案）
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF { return .utf8 }
        if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] == 0xFE { return .utf16LE }
        if bytes.count >= 2, bytes[0] == 0xFE, bytes[1] == 0xFF { return .utf16BE }

        // 2. 无 BOM 的 UTF-16：纯拉丁文本才有大量 0x00，靠这个特征认
        if let wide = bomlessUTF16(bytes) { return wide }

        // 3. 能不能严格按 UTF-8 走完
        if isUTF8(bytes) { return .utf8 }

        // 4. GB18030 的双字节结构
        if looksLikeGB18030(bytes) { return .gb18030 }

        return .windows1252
    }

    /// 无 BOM 的 UTF-16 只认「ASCII 为主」的文本：'A' 在 LE 里是 `41 00`，
    /// 在 BE 里是 `00 41`，所以看奇数位 / 偶数位的 0 占比就能分。
    /// 中文字幕的 UTF-16 两个字节都非零，这里认不出来 —— 那种情况很少见，
    /// 认不出会落到 UTF-8 校验失败、再落到 GB18030，用户还能手动切。
    private static func bomlessUTF16(_ bytes: [UInt8]) -> SubtitleTextEncoding? {
        guard bytes.count >= 16 else { return nil }
        let n = min(bytes.count, 4096)
        var zeroEven = 0
        var zeroOdd = 0
        for i in 0..<n where bytes[i] == 0 {
            if i % 2 == 0 { zeroEven += 1 } else { zeroOdd += 1 }
        }
        let pairs = n / 2
        guard pairs >= 8 else { return nil }
        // 至少三成的偶数对里有一个 0，才算 UTF-16
        if zeroOdd * 10 >= pairs * 3, zeroEven * 10 < pairs { return .utf16LE }
        if zeroEven * 10 >= pairs * 3, zeroOdd * 10 < pairs { return .utf16BE }
        return nil
    }

    /// 严格的 UTF-8 校验：不接受过长编码、孤立的续字节、越界。
    static func isUTF8(_ bytes: [UInt8]) -> Bool {
        var i = 0
        while i < bytes.count {
            let c = bytes[i]
            if c < 0x80 { i += 1; continue }

            var need = 0
            if c & 0xE0 == 0xC0 { need = 1 }        // 110xxxxx
            else if c & 0xF0 == 0xE0 { need = 2 }   // 1110xxxx
            else if c & 0xF8 == 0xF0 { need = 3 }   // 11110xxx
            else { return false }                    // 10xxxxxx 单独出现 / 11111xxx

            guard i + need < bytes.count else { return false }
            for k in 1...need where bytes[i + k] & 0xC0 != 0x80 { return false }
            i += need + 1
        }
        return true
    }

    /// GB18030 = 双字节（0x81-0xFE 引导 + 0x40-0xFE 跟随）+ 四字节（数字区）。
    /// 判据是「凑成对的高位字节远多于落单的高位字节」，这样纯 CP1252 的
    /// 欧洲文本（é 后面跟个普通字母）不会被误认成中文。
    static func looksLikeGB18030(_ bytes: [UInt8]) -> Bool {
        var i = 0
        var pairs = 0
        var stray = 0
        while i < bytes.count {
            let c = bytes[i]
            if c < 0x80 { i += 1; continue }

            // 四字节：81-FE  30-39  81-FE  30-39
            if i + 3 < bytes.count,
               isGBLead(c),
               (0x30...0x39).contains(bytes[i + 1]),
               isGBLead(bytes[i + 2]),
               (0x30...0x39).contains(bytes[i + 3]) {
                pairs += 2
                i += 4
                continue
            }
            // 双字节：81-FE  40-7E / 80-FE
            if i + 1 < bytes.count,
               isGBLead(c),
               (0x40...0x7E).contains(bytes[i + 1]) || (0x80...0xFE).contains(bytes[i + 1]) {
                pairs += 1
                i += 2
                continue
            }
            stray += 1
            i += 1
        }
        // 门槛定在 2 而不是 4：一个字幕文件当然很长，但单元测试和
        // 「只有两行字」的极短字幕也得认出来；2 个合法双字节对已经
        // 足够排除 CP1252 那种落单重音字母。
        guard pairs >= 2 else { return false }
        return pairs >= stray * 3
    }

    private static func isGBLead(_ b: UInt8) -> Bool { (0x81...0xFE).contains(b) }

    // MARK: - 解码

    /// 返回的 text 永不为 nil；判不出的编码会退化成 lossy UTF-8。
    static func decode(_ data: Data) -> (text: String, encoding: SubtitleTextEncoding) {
        let enc = detect(data)
        if let text = decode(data, as: enc) { return (text, enc) }
        return (String(decoding: data, as: UTF8.self), enc)
    }

    static func decode(_ data: Data, as encoding: SubtitleTextEncoding) -> String? {
        switch encoding {
        case .utf8:
            return String(data: stripBOM(data), encoding: .utf8)
        case .utf16LE:
            return String(data: stripBOM(data), encoding: .utf16LittleEndian)
        case .utf16BE:
            return String(data: stripBOM(data), encoding: .utf16BigEndian)
        case .gb18030:
            // kCFStringEncodingGB_18030_2000 = 0x0632
            return legacyDecode(data, cfEncoding: 0x0632)
        case .big5:
            // kCFStringEncodingBig5 = 0x0A03
            return legacyDecode(data, cfEncoding: 0x0A03)
        case .windows1252:
            // kCFStringEncodingWindowsLatin1 = 0x0500
            return legacyDecode(data, cfEncoding: 0x0500)
        }
    }

    static func stripBOM(_ data: Data) -> Data {
        let bytes = [UInt8](data.prefix(3))
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            return data.dropFirst(3)
        }
        if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] == 0xFE {
            return data.dropFirst(2)
        }
        if bytes.count >= 2, bytes[0] == 0xFE, bytes[1] == 0xFF {
            return data.dropFirst(2)
        }
        return data
    }

    /// GB18030 / CP1252 只走系统的文本转换表。Linux 上的 swift-corelibs-foundation
    /// 不带这些表，所以非 Darwin 平台直接返回 nil，由 `decode` 兜底成 lossy。
    /// 这样 Linux 上的单元测试只需要验证「探测对不对」和「不崩」。
    private static func legacyDecode(_ data: Data, cfEncoding: UInt32) -> String? {
        #if canImport(Darwin)
        let ns = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cfEncoding))
        guard ns != 0 else { return nil }
        return String(data: data, encoding: String.Encoding(rawValue: ns))
        #else
        _ = cfEncoding
        _ = data
        return nil
        #endif
    }
}
