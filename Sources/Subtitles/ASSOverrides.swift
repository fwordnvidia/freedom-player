import Foundation

/// ASS 覆盖块里的定位/淡入淡出信息。
///
/// 原来的 `parseASS` 是 `replacingOccurrences(of: #"\{[^}]*\}"#, with: "")` ——
/// 把所有 `{\pos(320,240)\an8}` 一删了之，于是每句字幕都乖乖躺在正下方居中。
/// 对白字幕这样没问题，但标题、注释、屏幕上的路牌全被压到同一条线上。
///
/// 这里只取「影响位置和可见时长」的那几个标签（\pos \move \an \fad），
/// 其余效果标签（颜色、旋转、描边）继续丢——自绘层不做也不影响可读性。
struct SubtitlePoint: Equatable {
    var x: Double
    var y: Double
}

struct ASSOverrides: Equatable {
    /// `\pos(x,y)`：ASS 的坐标系是脚本分辨率（PlayResX/Y），不是屏幕像素
    var position: SubtitlePoint?
    /// `\move(x1,y1,x2,y2[,t1,t2])`：只留首尾两点，中间插值交给渲染层
    var move: (from: SubtitlePoint, to: SubtitlePoint)? = nil
    /// `\an1`…`\an9`，小键盘布局（1=左下，5=正中，9=右上）
    var alignment: Int?
    /// `\fad(in,out)`，单位毫秒
    var fade: (inMS: Int, outMS: Int)? = nil
    /// `\c&HBBGGRR&` / `\1c&HBBGGRR&` 主色（nil = 保持默认白）
    var primaryColor: ASSColor.RGB? = nil
    /// `\3c&HBBGGRR&` 描边色
    var outlineColor: ASSColor.RGB? = nil
    /// `\alpha&HAA&` 整体不透明度（0…1，1 = 不透明）
    var alpha: Double? = nil

    var isEmpty: Bool {
        position == nil && move == nil && alignment == nil && fade == nil
    }

    static func == (lhs: ASSOverrides, rhs: ASSOverrides) -> Bool {
        lhs.position == rhs.position
            && lhs.alignment == rhs.alignment
            && lhs.fade?.inMS == rhs.fade?.inMS
            && lhs.fade?.outMS == rhs.fade?.outMS
            && lhs.move?.from == rhs.move?.from
            && lhs.move?.to == rhs.move?.to
    }
}

enum ASSOverride {

    /// 解析一串覆盖块（多个 `{...}` 的内容拼起来，中间用 `\` 隔开也行）。
    ///
    /// 只认四类标签，其余一律忽略 —— 宁可少渲染，不要因为一个没见过的标签
    /// 把整句字幕丢掉。
    static func parse(_ text: String) -> ASSOverrides {
        var out = ASSOverrides()

        // 颜色 / alpha 的参数**不带括号**（`\c&HFFFFFF&`），跟 `\pos(1,2)` 那套不是一回事，
        // 通用循环会把 `&HFFFFFF&` 当成标签名的一部分吃掉。所以先单独摘出来。
        var work = text
        work = extractColor(#"\\[1]?c&H([0-9A-Fa-f]{1,8})&?"#, from: work) { out.primaryColor = $0 }
        work = extractColor(#"\\3c&H([0-9A-Fa-f]{1,8})&?"#, from: work) { out.outlineColor = $0 }
        work = extractAlpha(#"\\[1]?a(?:lpha)?&H([0-9A-Fa-f]{1,2})&?"#, from: work) { out.alpha = $0 }

        let text = work
        var i = text.startIndex

        while i < text.endIndex {
            guard text[i] == "\\" else {
                i = text.index(after: i)
                continue
            }
            i = text.index(after: i)

            // 标签名：一直读到 '(' 或下一个 '\'
            var name = ""
            while i < text.endIndex, text[i] != "(", text[i] != "\\" {
                name.append(text[i])
                i = text.index(after: i)
            }

            // 参数：括号内逗号分隔
            var args: [String] = []
            if i < text.endIndex, text[i] == "(" {
                i = text.index(after: i)
                var current = ""
                while i < text.endIndex, text[i] != ")" {
                    if text[i] == "," {
                        args.append(current)
                        current = ""
                    } else {
                        current.append(text[i])
                    }
                    i = text.index(after: i)
                }
                if !current.trimmingCharacters(in: .whitespaces).isEmpty {
                    args.append(current)
                }
                if i < text.endIndex { i = text.index(after: i) }   // 跳过 ')'
            }

            // ASS 有一半标签不带括号：`\an8` 是 "an" + 数字 8，不是 `\an(8)`。
            // 先按括号取了参数；没有括号就把标签名尾巴上的数字拆出来当参数。
            var tagName = name.lowercased()
            var tagArgs = args.map { $0.trimmingCharacters(in: .whitespaces) }
            if tagArgs.isEmpty, let split = splitTrailingNumber(tagName) {
                tagName = split.name
                tagArgs = split.args
            }

            apply(tagName, tagArgs, into: &out)
        }
        return out
    }

    /// "an8" → ("an", ["8"])；"fscx110" → ("fscx", ["110"])；"fad" → nil
    static func splitTrailingNumber(_ name: String) -> (name: String, args: [String])? {
        var idx = name.endIndex
        while idx > name.startIndex {
            let prev = name.index(before: idx)
            let c = name[prev]
            if c.isNumber || c == "." || c == "-" { idx = prev } else { break }
        }
        guard idx < name.endIndex else { return nil }
        let head = String(name[name.startIndex..<idx])
        guard !head.isEmpty else { return nil }
        return (head, [String(name[idx...])])
    }

    private static func apply(_ name: String, _ args: [String], into out: inout ASSOverrides) {
        switch name {
        case "pos":
            guard args.count >= 2, let x = num(args[0]), let y = num(args[1]) else { return }
            out.position = SubtitlePoint(x: x, y: y)

        case "move":
            guard args.count >= 4,
                  let x1 = num(args[0]), let y1 = num(args[1]),
                  let x2 = num(args[2]), let y2 = num(args[3]) else { return }
            out.move = (SubtitlePoint(x: x1, y: y1), SubtitlePoint(x: x2, y: y2))

        case "an":
            guard let v = num(args.first ?? ""), (1...9).contains(v) else { return }
            out.alignment = Int(v)

        case "fad":
            guard args.count >= 2, let a = num(args[0]), let b = num(args[1]) else { return }
            out.fade = (inMS: max(0, Int(a)), outMS: max(0, Int(b)))

        // 颜色：\c 和 \1c 等价（都是主色）。参数是 `&HBBGGRR&`，BGR 顺序，
        // 所以这里直接用 ASSColor 解析，不要自己移位
        case "c", "1c":
            guard let raw = args.first, let rgb = ASSColor.parse(raw) else { return }
            out.primaryColor = rgb

        case "3c":
            guard let raw = args.first, let rgb = ASSColor.parse(raw) else { return }
            out.outlineColor = rgb

        case "alpha", "1a":
            guard let raw = args.first, let a = ASSColor.parseAlpha(raw) else { return }
            out.alpha = a

        default:
            return   // \b1 \i1 \fscx110 \blur2 … 全忽略
        }
    }

    /// 摘出 `\c&HBBGGRR&` 这类标签，回调解析结果，返回删掉该标签后的文本
    private static func extractColor(_ pattern: String, from text: String,
                                     apply: (ASSColor.RGB) -> Void) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return text }
        var result = text
        let matches = re.matches(in: result, range: NSRange(result.startIndex..., in: result))
        for m in matches.reversed() {
            guard m.numberOfRanges > 1,
                  let r = Range(m.range(at: 1), in: result),
                  let rgb = ASSColor.parse(String(result[r])) else { continue }
            apply(rgb)
            if let full = Range(m.range(at: 0), in: result) { result.removeSubrange(full) }
        }
        return result
    }

    private static func extractAlpha(_ pattern: String, from text: String,
                                     apply: (Double) -> Void) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return text }
        var result = text
        let matches = re.matches(in: result, range: NSRange(result.startIndex..., in: result))
        for m in matches.reversed() {
            guard m.numberOfRanges > 1,
                  let r = Range(m.range(at: 1), in: result),
                  let a = ASSColor.parseAlpha(String(result[r])) else { continue }
            apply(a)
            if let full = Range(m.range(at: 0), in: result) { result.removeSubrange(full) }
        }
        return result
    }

    private static func num(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, let v = Double(t), v.isFinite else { return nil }
        return v
    }

    /// 从一个 Dialogue 的 Text 字段里取出所有 `{...}` 的内容（按出现顺序拼起来）
    static func extractOverrideText(from body: String) -> String {
        let pattern = #"\{([^}]*)\}"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return "" }
        let ns = body as NSString
        let range = NSRange(location: 0, length: ns.length)
        var out = ""
        for m in re.matches(in: body, options: [], range: range) where m.numberOfRanges > 1 {
            // 每块内容本来就以 `\` 开头（`\an8\pos(...)`），直接拼不会黏：
            // 加分隔符反而会拼出 `\\`，把「两个标签」变成「一个空标签」。
            out += ns.substring(with: m.range(at: 1))
        }
        return out
    }
}
