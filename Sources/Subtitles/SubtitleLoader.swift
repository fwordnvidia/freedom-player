import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// 放在独立文件里而不是 SubtitleRender.swift：那边 import 了 SwiftUI，
// 一进来就没法在 Linux 上编译，而「取字节 → 判编码 → 给 UI 留重解口子」
// 这段逻辑恰恰是最该被测试盯住的。

/// 字幕下载 + 编码兜底。
///
/// 编码判断全交给 `SubtitleEncoding`（BOM → UTF-16 → UTF-8 合法性 → GB18030 特征），
/// 这里只负责取字节和给 UI 留一个「手动重解」的口子：有些字幕既不是 UTF-8
/// 也不是 GB（比如台版 Big5），探测只能猜个大概，让用户指定最省事。
enum SubtitleLoader {

    struct Payload: Equatable {
        let text: String
        let encoding: SubtitleTextEncoding
        /// 原始字节留一份 —— 用户觉得乱码时可以直接换编码重解，不用再下一次
        let raw: Data

        static func == (lhs: Payload, rhs: Payload) -> Bool {
            lhs.text == rhs.text && lhs.encoding == rhs.encoding
        }
    }

    static func fetch(_ url: URL) async throws -> String {
        try await fetchPayload(url).text
    }

    static func fetchPayload(_ url: URL, headers: [String: String] = [:]) async throws -> Payload {
        var req = URLRequest(url: url)
        for (key, value) in headers {
            req.setValue(value, forHTTPHeaderField: key)
        }
        // 首次取某条**内嵌**字幕轨时，Jellyfin 要先跑一次 ffmpeg 把轨提取到
        // /config/data/subtitles/… 再回包。实测某部动画剧集 S01E03 的
        // idx4(ass) + idx5(sup) 提取花了 **19 秒**（21:25:19 起，21:25:38 完成）。
        // 原来 20 秒的超时正好卡在这条线上 —— 用户在菜单里选完字幕、等一会儿、
        // 什么都没发生，原因就是请求被本地超时掐断了。
        // 第二次起走服务端缓存，会很快。
        req.timeoutInterval = 60
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw URLError(.badServerResponse,
                           userInfo: [NSLocalizedDescriptionKey: "Subtitle HTTP \(http.statusCode)"])
        }
        return decode(data)
    }

    /// 自动探测
    static func decode(_ data: Data) -> Payload {
        let r = SubtitleEncoding.decode(data)
        return Payload(text: r.text, encoding: r.encoding, raw: data)
    }

    /// 用户手动指定编码重解（解不出来就退回自动结果）
    static func decode(_ data: Data, as encoding: SubtitleTextEncoding) -> Payload {
        if let text = SubtitleEncoding.decode(data, as: encoding) {
            return Payload(text: text, encoding: encoding, raw: data)
        }
        return decode(data)
    }
}
