import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(FoundationXML)
import FoundationXML
#endif

/// WebDAV 目录项
struct WebDAVEntry: Identifiable, Equatable, Hashable {
    var id: String { path }
    let name: String
    let href: String
    let path: String
    let isDirectory: Bool
    let size: Int64?
    let modifiedAt: String?
    let isVideo: Bool
    let isSubtitle: Bool
    let isImage: Bool

    var fileExtension: String {
        (name as NSString).pathExtension.lowercased()
    }

    var stem: String {
        (name as NSString).deletingPathExtension
    }
}

/// 纯 Foundation WebDAV PROPFIND 构造与 XML Multistatus 解析器
enum WebDAVProtocol {

    static let videoExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "mov", "ts", "m2ts", "avi", "wmv", "flv", "webm", "mpg", "mpeg", "iso", "vob"
    ]

    static let subtitleExtensions: Set<String> = [
        "ass", "ssa", "srt", "vtt", "sub", "idx", "sup", "smi", "txt"
    ]

    static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "webp", "bmp"
    ]

    static let propfindBody = """
    <?xml version="1.0" encoding="utf-8"?>
    <D:propfind xmlns:D="DAV:">
      <D:prop>
        <D:displayname/>
        <D:resourcetype/>
        <D:getcontentlength/>
        <D:getlastmodified/>
      </D:prop>
    </D:propfind>
    """

    static func basicAuthHeader(username: String, password: String) -> String? {
        let u = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !u.isEmpty || !password.isEmpty else { return nil }
        let raw = "\(u):\(password)"
        let encoded = Data(raw.utf8).base64EncodedString()
        return "Basic \(encoded)"
    }

    static func propfindRequest(url: URL, username: String, password: String, depth: String = "1") -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = "PROPFIND"
        req.setValue(depth, forHTTPHeaderField: "Depth")
        req.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        if let auth = basicAuthHeader(username: username, password: password) {
            req.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        req.httpBody = Data(propfindBody.utf8)
        return req
    }

    /// 构造标准化的绝对路径（去掉末尾多余斜杠，保留根 `/`）
    static func normalizedPath(_ raw: String) -> String {
        let decoded = raw.removingPercentEncoding ?? raw
        var p = decoded
        if let u = URL(string: raw), u.scheme != nil {
            p = u.path
        } else if let idx = decoded.firstIndex(of: "?") {
            p = String(decoded[..<idx])
        }
        while p.contains("//") {
            p = p.replacingOccurrences(of: "//", with: "/")
        }
        if p.count > 1, p.hasSuffix("/") {
            p.removeLast()
        }
        return p.isEmpty ? "/" : p
    }

    static func parseMultistatus(data: Data, requestURL: URL) -> [WebDAVEntry] {
        let parser = MultistatusXMLParser(data: data)
        let rawItems = parser.parse()
        let reqPath = normalizedPath(requestURL.path)

        var entries: [WebDAVEntry] = []
        var seenPaths = Set<String>()

        for item in rawItems {
            let trimmedHref = item.href.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedHref.isEmpty else { continue }
            let resolvedURL = URL(string: trimmedHref, relativeTo: requestURL)?.absoluteURL
            let rawPath = resolvedURL?.path ?? trimmedHref
            let normPath = normalizedPath(rawPath)

            // 过滤目录本身（PROPFIND Depth:1 响应的第一条通常是当前目录自己）
            if normPath == reqPath { continue }
            if !seenPaths.insert(normPath).inserted { continue }

            let fallbackName = (normPath as NSString).lastPathComponent
            let cleanDisplay = item.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = !fallbackName.isEmpty ? fallbackName : cleanDisplay
            guard !name.isEmpty, !name.hasPrefix(".") else { continue }

            let ext = (name as NSString).pathExtension.lowercased()
            let isDir = item.isCollection || trimmedHref.hasSuffix("/")
            let isVideo = !isDir && videoExtensions.contains(ext)
            let isSubtitle = !isDir && subtitleExtensions.contains(ext)
            let isImage = !isDir && imageExtensions.contains(ext)

            entries.append(WebDAVEntry(
                name: name,
                href: trimmedHref,
                path: normPath,
                isDirectory: isDir,
                size: item.contentLength,
                modifiedAt: item.lastModified.isEmpty ? nil : item.lastModified,
                isVideo: isVideo,
                isSubtitle: isSubtitle,
                isImage: isImage
            ))
        }

        return entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// 解析相对 href 成完整下载/播放 URL
    static func resolveURL(href: String, baseURL: URL) -> URL? {
        if let u = URL(string: href, relativeTo: baseURL)?.absoluteURL {
            return u
        }
        let encoded = href.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? href
        return URL(string: encoded, relativeTo: baseURL)?.absoluteURL
    }

    /// 从同目录项中自动匹配外挂字幕（同名或 `视频名.lang.ext`）
    static func matchingSubtitles(for video: WebDAVEntry, in entries: [WebDAVEntry]) -> [WebDAVEntry] {
        let videoStem = video.stem.lowercased()
        let subs = entries.filter { $0.isSubtitle }
        return subs.filter { sub in
            let subStem = sub.stem.lowercased()
            if subStem == videoStem { return true }
            if subStem.hasPrefix(videoStem + ".") || subStem.hasPrefix(videoStem + "_") || subStem.hasPrefix(videoStem + "-") {
                return true
            }
            return false
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// 查找目录内的封面图（poster / cover / folder / fanart）
    static func folderPoster(in entries: [WebDAVEntry]) -> WebDAVEntry? {
        let images = entries.filter { $0.isImage }
        let priority = ["poster", "cover", "folder", "backdrop", "fanart"]
        for key in priority {
            if let hit = images.first(where: { $0.stem.lowercased() == key }) {
                return hit
            }
        }
        return images.first
    }
}

private final class MultistatusXMLParser: NSObject, XMLParserDelegate {
    struct RawResponse {
        var href: String = ""
        var displayName: String = ""
        var isCollection: Bool = false
        var contentLength: Int64?
        var lastModified: String = ""
    }

    private let data: Data
    private var responses: [RawResponse] = []
    private var current: RawResponse?
    private var currentText: String = ""
    private var inResourceType = false

    init(data: Data) {
        self.data = data
    }

    func parse() -> [RawResponse] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldProcessNamespaces = true
        parser.parse()
        return responses
    }

    private func localName(_ elementName: String, qualifiedName: String?) -> String {
        let raw = elementName.isEmpty ? (qualifiedName ?? "") : elementName
        if let idx = raw.lastIndex(of: ":") {
            return String(raw[raw.index(after: idx)...]).lowercased()
        }
        return raw.lowercased()
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        let name = localName(elementName, qualifiedName: qName)
        currentText = ""
        if name == "response" {
            current = RawResponse()
        } else if name == "resourcetype" {
            inResourceType = true
        } else if name == "collection", inResourceType {
            current?.isCollection = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        let name = localName(elementName, qualifiedName: qName)
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "href":
            if current?.href.isEmpty == true {
                current?.href = trimmed
            }
        case "displayname":
            if current?.displayName.isEmpty == true {
                current?.displayName = trimmed
            }
        case "getcontentlength":
            if let len = Int64(trimmed) {
                current?.contentLength = len
            }
        case "getlastmodified":
            if current?.lastModified.isEmpty == true {
                current?.lastModified = trimmed
            }
        case "resourcetype":
            inResourceType = false
        case "response":
            if let item = current {
                responses.append(item)
            }
            current = nil
        default:
            break
        }
        currentText = ""
    }
}
