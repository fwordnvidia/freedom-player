import Foundation

/// 发给 Jellyfin `POST /Items/{id}/PlaybackInfo` 的设备能力描述。
///
/// **不传这个，服务端就只能瞎猜**：它会退回到一个最保守的 profile，
/// 生成 `mpegts` 封装、并且只出音频轨（实测 BANDWIDTH 只有音频码率那么大）。
/// 表现就是「有声音没画面」。
///
/// 传了对的 profile，服务端才会回一个 `TranscodingUrl`，那条 URL 才是能播的：
/// ```text
/// 手工拼  → BANDWIDTH=640000   mpegts  .ts
/// 用这个  → BANDWIDTH=32106799 fMP4    .mp4（EXT-X-MAP + .mp4 分片）
/// ```
///
/// 纯 Foundation，可以在 Linux 上断言它的 JSON 结构。
struct JFDeviceProfile: Codable, Equatable {

    struct Profile: Codable, Equatable {
        var Container: String
        /// JSON 字段叫 `Type`，但 Swift 里属性不能叫 `Type`（与 `foo.Type` 冲突），所以改名 + CodingKeys
        var itemType: String
        var VideoCodec: String?
        var AudioCodec: String?
        /// JSON 里叫 `Protocol`（同样不能直接用作属性名）
        var transport: String?
        var Context: String?
        var MaxAudioChannels: String?
        var MinSegments: String?
        var BreakOnNonKeyFrames: Bool?

        enum CodingKeys: String, CodingKey {
            case Container, VideoCodec, AudioCodec, Context
            case MaxAudioChannels, MinSegments, BreakOnNonKeyFrames
            case itemType = "Type"
            case transport = "Protocol"
        }
    }

    struct SubtitleProfile: Codable, Equatable {
        var Format: String
        var Method: String
    }

    var Name: String
    var MaxStreamingBitrate: Int
    var DirectPlayProfiles: [Profile]
    var TranscodingProfiles: [Profile]
    var ContainerProfiles: [Profile]
    var CodecProfiles: [Profile]
    var SubtitleProfiles: [SubtitleProfile]

    static let appleTV: JFDeviceProfile = {
        JFDeviceProfile(
            Name: "Apple TV",
            MaxStreamingBitrate: 120_000_000,
            DirectPlayProfiles: [
                // tvOS 原生能解的容器/编码。hevc + dolbyvision 要写上，
                // 否则服务端会把本来能直连的 4K DV 片源判成"必须转码"
                Profile(Container: "mp4,m4v,mov", itemType: "Video",
                        VideoCodec: "h264,hevc,dolbyvision",
                        AudioCodec: "aac,ac3,eac3,alac,mp3,flac,opus",
                        transport: nil, Context: nil,
                        MaxAudioChannels: nil, MinSegments: nil, BreakOnNonKeyFrames: nil)
            ],
            TranscodingProfiles: [
                // mp4 = fMP4 分片。这一条是关键：
                // ts 封装会把 Dolby Vision 的元数据冲掉，电视收到"假 DV"直接黑屏
                Profile(Container: "mp4", itemType: "Video",
                        VideoCodec: "hevc,h264",
                        AudioCodec: "aac,eac3,ac3",
                        transport: "hls", Context: "Streaming",
                        MaxAudioChannels: "6", MinSegments: "1",
                        BreakOnNonKeyFrames: true)
            ],
            ContainerProfiles: [],
            CodecProfiles: [],
            SubtitleProfiles: [
                // 文本轨：全部走 External，客户端自绘（能调样式、平移、换编码重解）
                SubtitleProfile(Format: "srt", Method: "External"),
                SubtitleProfile(Format: "vtt", Method: "External"),
                SubtitleProfile(Format: "subrip", Method: "External"),
                SubtitleProfile(Format: "ass", Method: "External"),
                SubtitleProfile(Format: "ssa", Method: "External"),
                SubtitleProfile(Format: "mov_text", Method: "External"),
                // 位图轨：文本接口取不到（实测 PGS 的 Stream.srt 返回 400），
                // 只能让服务端烧进画面
                SubtitleProfile(Format: "pgssub", Method: "Encode"),
                SubtitleProfile(Format: "dvdsub", Method: "Encode"),
                SubtitleProfile(Format: "dvbsub", Method: "Encode")
            ]
        )
    }()

    /// PlaybackInfo 的请求体
    ///
    /// **不要在 body 里塞 `SubtitleStreamIndex` / `SubtitleMethod`** —— 实测（Jellyfin 12.4）
    /// 服务端直接忽略：返回的 `TranscodingUrl` 里既没有这两个参数，实际转码也仍按源里
    /// `IsDefault` 的轨自行决定。真正生效的位置是 master.m3u8 的 query，
    /// 见 `JellyfinEndpoints.transcodingURL(_:relativeTo:subtitleStreamIndex:subtitleMethod:)`。
    func requestBody(userId: String) -> Data {
        let payload = RequestPayload(
            UserId: userId,
            MaxStreamingBitrate: MaxStreamingBitrate,
            DeviceProfile: self
        )
        return (try? JSONEncoder().encode(payload)) ?? Data()
    }

    struct RequestPayload: Codable {
        var UserId: String
        var MaxStreamingBitrate: Int
        var DeviceProfile: JFDeviceProfile
    }
}
