import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Quick Connect：电视上不输密码的登录方式。
///
/// 实测（Jellyfin 12.4，2026-11-04）：
/// ```text
/// GET  /QuickConnect/Enabled                      → true            （公开）
/// POST /QuickConnect/Initiate                     → {Secret, Code}  （**必须带 Authorization 头**，否则 400 "Error processing request."）
/// GET  /QuickConnect/Connect?secret=…             → {Authenticated} （公开，未授权时 false）
/// POST /QuickConnect/Authorize?code=…&userId=…    → 204/200         （要用户/管理员身份，网页里点确认）
/// POST /Users/AuthenticateWithQuickConnect {Secret} → JFAuthResult   （secret 未被授权时 404）
/// ```
struct JFQuickConnectResult: Codable {
    var Authenticated: Bool
    var Secret: String
    var Code: String
    var DeviceId: String?
    var DeviceName: String?
    var AppName: String?
    var AppVersion: String?
    var DateAdded: String?
}

extension JellyfinEndpoints {

    /// 服务器是否开启了 Quick Connect（公开接口，登录前就能问）
    func quickConnectEnabledRequest() -> URLRequest {
        request("QuickConnect/Enabled", tokenOverride: "")
    }

    /// 拿一个 6 位码。
    ///
    /// 注意：这个接口**要带 Authorization 头**（Token 可以是空的），
    /// 不带头会得到 `400 Error processing request.` —— 实测行为，不带头看起来像"接口坏了"。
    func quickConnectInitiateRequest() -> URLRequest {
        request("QuickConnect/Initiate", method: "POST")
    }

    /// 轮询：用户在网页里确认后 `Authenticated` 会变 true
    func quickConnectConnectRequest(secret: String) -> URLRequest {
        request("QuickConnect/Connect", query: ["secret": secret], tokenOverride: "")
    }

    /// 网页/手机端确认这一步（客户端本身用不到，测试和 CLI 用）
    func quickConnectAuthorizeRequest(code: String, userId: String) -> URLRequest {
        request("QuickConnect/Authorize", query: ["code": code, "userId": userId], method: "POST")
    }

    /// 用已授权的 secret 换正式 token
    func quickConnectAuthenticateRequest(secret: String) throws -> URLRequest {
        var req = request("Users/AuthenticateWithQuickConnect", method: "POST", tokenOverride: "")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["Secret": secret])
        return req
    }
}

/// 轮询参数：电视上等用户去手机/电脑上确认，通常 10–30 秒
struct QuickConnectPolling {
    var interval: Double = 2
    var timeout: Double = 300

    /// 给 UI 算进度用：已经等了多久 / 还要等多久
    static func shouldGiveUp(elapsed: Double, config: QuickConnectPolling) -> Bool {
        elapsed >= config.timeout
    }
}
