import Foundation

/// "401 只上报一次"的闸门。
///
/// 为什么单独抽出来：App 一进首页会并发打好几个接口（首页、媒体库、当前用户、图片），
/// token 一旦失效，每个失败都会各自弹一个「加载失败」。实测 2026-11-05 就是这样——
/// 弹窗糊满整屏，连设置 tab 都点不进去，用户只能删 App。
///
/// 逻辑很小但很关键，抽成纯类型就能在 Linux 上直接断言，不用起 URLSession。
struct AuthFailureGate: Equatable {
    private(set) var reported = false

    /// 第一次返回 true，之后一直 false
    mutating func shouldReport() -> Bool {
        guard !reported else { return false }
        reported = true
        return true
    }

    /// 重新登录后复位（新 client 用新实例，这个主要给原地复用的场景）
    mutating func reset() {
        reported = false
    }
}
