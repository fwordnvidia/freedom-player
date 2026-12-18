import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 起播 / 播放失败的分类。
///
/// 原来的写法是 `loadError = "起播失败：\(error.localizedDescription)"` ——
/// 直接把 `NSURLErrorDomain error -1009` 这类东西糊到用户脸上，
/// 既不知道是网断了还是密码错了，也不知道点重试有没有用。
///
/// 这里把错误分成「能自己恢复」「要做点什么才能恢复」「重试也没用」三档，
/// 每一档给出中文说明 + 一句可操作建议。
enum PlaybackFailure: Equatable {
    /// 没网 / 网络切换
    case offline
    /// 有网但连不上这台服务器（地址错、服务没起、不在同一局域网）
    case unreachable
    /// 超时
    case timeout
    /// 401：token 过期或被撤销，要重新登录
    case unauthorized
    /// 403：登录有效但没权限看这个条目
    case forbidden
    /// 404：条目被删了 / 媒体库刚扫描过
    case notFound
    /// 429：服务器在限流
    case rateLimited
    /// 其他 5xx
    case server(Int)
    /// 200 但内容是空的 / 解不开
    case badResponse
    /// 编码或容器不支持（比如 DV P5 的 mkv 直接播）
    case unsupported
    case cancelled
    case unknown(String)

    /// 能不能靠「再试一次」解决
    var canRetry: Bool {
        switch self {
        case .offline, .unreachable, .timeout, .rateLimited, .server, .badResponse:
            return true
        case .unauthorized, .forbidden, .notFound, .unsupported, .cancelled, .unknown:
            return false
        }
    }

    /// 要不要把用户踢回登录页
    var requiresReauth: Bool {
        if case .unauthorized = self { return true }
        return false
    }

    /// 一句话说清发生了什么
    var message: String {
        switch self {
        case .offline:      return L10n.t("网络没连上", "No Network Connection")
        case .unreachable:  return L10n.t("连不上服务器", "Cannot Reach Server")
        case .timeout:      return L10n.t("服务器响应超时", "Server Timed Out")
        case .unauthorized: return L10n.t("登录已过期", "Session Expired")
        case .forbidden:    return L10n.t("没有权限播放这一条", "Permission Denied")
        case .notFound:     return L10n.t("服务器上找不到这一条", "Item Not Found")
        case .rateLimited:  return L10n.t("服务器正在限流", "Server Rate Limited")
        case .server(let code): return L10n.t("服务器出错（\(code)）", "Server Error (\(code))")
        case .badResponse:  return L10n.t("服务器返回的内容看不懂", "Invalid Server Response")
        case .unsupported:  return L10n.t("这个格式播不了", "Unsupported Format")
        case .cancelled:    return L10n.t("已取消", "Cancelled")
        case .unknown(let s): return s.isEmpty ? L10n.t("未知错误", "Unknown Error") : s
        }
    }

    /// 一句「那我现在该干什么」
    var hint: String? {
        switch self {
        case .offline:      return L10n.t("检查一下网络，连上后点重试", "Check your network connection and retry.")
        case .unreachable:  return L10n.t("确认 \(ServerHint.placeholder) 还开着、和电视在同一个网段", "Make sure \(ServerHint.placeholder) is running and on the same LAN.")
        case .timeout:      return L10n.t("服务器可能正忙，过一会儿再试", "The server may be busy. Try again shortly.")
        case .unauthorized: return L10n.t("重新登录一次", "Please sign in again.")
        case .forbidden:    return L10n.t("换个账号，或者让管理员给权限", "Try another account or ask your admin for access.")
        case .notFound:     return L10n.t("刷新媒体库后再试", "Refresh the library and try again.")
        case .rateLimited:  return L10n.t("等十几秒再试", "Wait a few seconds and retry.")
        case .server:       return L10n.t("看服务器的日志，稍后重试", "Check server logs and retry later.")
        case .badResponse:  return L10n.t("重试一次；一直这样就检查服务器版本", "Retry once, or check your server status.")
        case .unsupported:  return L10n.t("先转成 H.264/HEVC 的 mp4，或者换一条片源", "Switch player engine or try another media source.")
        case .cancelled:    return nil
        case .unknown:      return L10n.t("重试；一直失败就记下时间点查日志", "Retry or check playback logs for details.")
        }
    }

    /// 给 UI 用的短标签（重试按钮旁边那个）
    var retryLabel: String? { canRetry ? L10n.t("重试", "Retry") : nil }
}

enum ServerHint {
    static var placeholder: String { L10n.t("媒体服务器", "media server") }
}

/// 自动重试的时间表。
///
/// 只有 `canRetry` 的失败才会排重试；401 之类重试多少次都一样，
/// 排了只会让用户多等十几秒才看到「请重新登录」。
struct RetryPlan: Equatable {
    /// 总尝试次数（含第一次）。0 表示不重试。
    let attempts: Int
    /// 每次重试前等多久（秒）
    let delays: [TimeInterval]

    static let none = RetryPlan(attempts: 0, delays: [])

    static func forFailure(_ f: PlaybackFailure) -> RetryPlan {
        switch f {
        case .offline:      return RetryPlan(attempts: 3, delays: [2, 5])
        case .unreachable:  return RetryPlan(attempts: 3, delays: [1, 3])
        case .timeout:      return RetryPlan(attempts: 3, delays: [1, 2])
        case .rateLimited:  return RetryPlan(attempts: 2, delays: [10])
        case .server:       return RetryPlan(attempts: 3, delays: [1, 3])
        case .badResponse:  return RetryPlan(attempts: 2, delays: [1])
        default:            return .none
        }
    }

    /// 第 n 次（从 0 开始）重试前该等多久；超出表长就用最后一个
    func delay(forAttempt n: Int) -> TimeInterval {
        guard !delays.isEmpty else { return 0 }
        return delays[min(n, delays.count - 1)]
    }
}

enum PlaybackErrorClassifier {

    /// 把任意 Error 归类。URLSession 的错误在 Linux 与 Apple 上都是 `URLError`。
    static func classify(_ error: Error) -> PlaybackFailure {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return .offline
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .appTransportSecurityRequiresSecureConnection:
                return .unreachable
            case .timedOut:
                return .timeout
            case .cancelled:
                return .cancelled
            case .badURL, .unsupportedURL:
                return .unknown(L10n.t("地址不对", "Invalid URL"))
            case .badServerResponse, .cannotParseResponse:
                return .badResponse
            default:
                return .unknown(urlError.localizedDescription)
            }
        }
        if (error as? DecodingError) != nil { return .badResponse }
        return .unknown(error.localizedDescription)
    }

    /// HTTP 状态码 → 分类。2xx 不该走到这里，传进来就说明 body 有问题。
    static func classify(status: Int) -> PlaybackFailure {
        switch status {
        case 200..<300: return .badResponse
        case 401:       return .unauthorized
        case 403:       return .forbidden
        case 404:       return .notFound
        case 408:       return .timeout
        case 429:       return .rateLimited
        case 500..<600: return .server(status)
        default:        return .unknown("HTTP \(status)")
        }
    }

    /// 一次响应的完整判定：先看状态码，再考虑「200 但空的」
    static func classify(status: Int, byteCount: Int) -> PlaybackFailure? {
        if !(200..<300).contains(status) { return classify(status: status) }
        if byteCount == 0 { return .badResponse }
        return nil
    }

    /// 给用户看的一整段（标题 + 建议），UI 直接显示
    static func displayText(_ f: PlaybackFailure) -> String {
        guard let hint = f.hint else { return f.message }
        return "\(f.message)\n\(hint)"
    }
}
