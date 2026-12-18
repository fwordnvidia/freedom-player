import Foundation

/// 播放中途失败时该怎么办。
///
/// 和「起播失败」不是一回事：起播失败重试几次就行，但**播到一半断了**要考虑更多——
/// 尤其是服务端给的 `TranscodingUrl` 里带着 `PlaySessionId` 和 `Tag`，
/// Jellyfin 一重启这两个就作废，那条 URL 会直接 404。这时候盲目重试同一条 URL
/// 永远失败，必须重新走一次 `PlaybackInfo` 换一条新的。
///
/// 规则：
/// ```text
/// 401 / 403 / 404  ->  renegotiate（URL 或 token 过期，换一条新的）
/// 5xx              ->  退避重试
/// 断网             ->  退避重试（网络恢复后同一条 URL 还能用）
/// 重试次数用尽      ->  giveUp
/// ```
enum PlaybackRecovery {

    enum Action: Equatable {
        /// 立刻重试（同一条 URL）
        case retryNow
        /// 等一会儿再重试（同一条 URL）
        case retryAfter(TimeInterval)
        /// 重新请求 PlaybackInfo，拿新的 TranscodingUrl
        case renegotiate
        /// 放弃，显示错误
        case giveUp
    }

    /// 起播最多试几次（不含第一次）
    static let maxStartAttempts = 2
    /// 播放中途最多恢复几次
    static let maxRecoveryAttempts = 4
    /// 退避表（秒）
    static let backoff: [TimeInterval] = [1, 2, 5, 10]

    /// 这个失败值不值得重试同一条 URL
    static func isStaleURL(_ failure: PlaybackFailure) -> Bool {
        switch failure {
        case .unauthorized, .notFound:
            return true
        default:
            return false
        }
    }

    /// 决定下一步
    /// - Parameters:
    ///   - failure: 分类后的失败
    ///   - attempt: 这是第几次恢复尝试（从 1 开始）
    ///   - isStartup: 是不是起播阶段（起播的容忍度比中途低）
    static func plan(for failure: PlaybackFailure,
                     attempt: Int,
                     isStartup: Bool) -> Action {
        guard attempt >= 1 else { return .retryNow }

        let limit = isStartup ? maxStartAttempts : maxRecoveryAttempts
        if attempt > limit { return .giveUp }

        // URL / 凭证过期：同一条 URL 重试多少次都没用
        if isStaleURL(failure) { return .renegotiate }

        switch failure {
        case .offline, .unreachable, .timeout, .rateLimited, .server:
            let idx = min(attempt - 1, backoff.count - 1)
            return .retryAfter(backoff[idx])
        case .unauthorized, .notFound:
            return .renegotiate
        case .forbidden:
            // 没权限就是没权限，重试多少次都一样
            return .giveUp
        case .unsupported, .badResponse, .cancelled:
            // 这几类是「内容/请求本身有问题」，重试不会变好
            return .giveUp
        case .unknown:
            // 没分类的错先按网络抖处理
            let idx = min(attempt - 1, backoff.count - 1)
            return .retryAfter(backoff[idx])
        }
    }

    /// 换新 URL 之后要不要从原位置继续（而不是从头播）
    /// —— 除了起播阶段，任何中途恢复都必须续播，否则用户会看到"跳回开头"
    static func shouldResume(from seconds: Double, isStartup: Bool) -> Bool {
        guard !isStartup else { return false }
        return seconds > 1
    }

    /// 恢复次数用完之后的文案
    static func exhaustedMessage(_ failure: PlaybackFailure) -> String {
        L10n.t("播放中断了 \(maxRecoveryAttempts) 次。\(failure.hint ?? "")",
               "Playback interrupted \(maxRecoveryAttempts) times. \(failure.hint ?? "")")
    }
}
