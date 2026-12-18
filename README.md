# Freedom Player

[简体中文](#简体中文) | [English](#english)

![Platform: tvOS](https://img.shields.io/badge/Platform-tvOS%2018%2B-black)
![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-blue)
![Engines: AetherEngine + MPVKit + AVPlayer](https://img.shields.io/badge/Engines-AetherEngine%20%2B%20MPVKit%20%2B%20AVPlayer-6f42c1)
![Jellyfin 12.4+ Ready](https://img.shields.io/badge/Jellyfin-12.4%2B%20Ready-00a4dc)

**Freedom Player** 是一款开源的 Apple TV（tvOS）原画直连媒体播放器。它把 **AetherEngine + MPVKit + AVPlayer** 三套引擎装进同一个壳子，按片源、音轨与字幕能力智能接力：4K 蓝光原盘直接点亮电视原生 **TV-Led 杜比视界** 与 **Dolby Atmos / DTS:X**，重度 ASS/SSA 特效番剧交给 **MPV (libass)**，日常流媒体交给系统 **AVPlayer** 秒播。全程免服务端转码，支持 **Jellyfin 12.4+、Emby、WebDAV、SMB2/SMB3** 与网络直链。

> **不挑服务器算力，不逼你在“原盘杜比音画”与“满血特效字幕”之间二选一。**

---

## 简体中文

### 为什么需要另一个 Apple TV 播放器？

过去在 Apple TV 上看本地原盘，常见三个无奈：

1. **用 mpv 内核看番剧很爽，但点不亮电视原生 TV-Led 杜比视界和 Dolby MAT 全景声。** 复杂 ASS 特效字幕有救了，电视却只能走 SDR 或普通 PCM，高端回音壁与电视画质芯片的看家本领全被浪费。
2. **用原生回环播放器能点亮杜比双灯，遇到重度特效 ASS 字幕又容易抓瞎。** 字幕叠字、错位、字体还原不全，最后只能在“好画质”和“好字幕”之间反复切换。
3. **老款初代 Apple TV 4K 容易在杜比视界转换和空间音频解码上过载。** 本地切片生产速度掉到 1.0x 以下，播放两三秒就循环卡顿，回音壁还跟着断音。

**Freedom Player 的解法不是二选一，而是三引擎接力。** 4K 原盘让 AetherEngine 负责杜比视界与无损空间音频；特效字幕番剧让 MPVKit 的 libass 精准还原；普通 H.264/HEVC 流媒体交给系统 AVPlayer。解码、杜比视界 P7 转换和 TrueHD 7.1.4 渲染全部在 Apple TV 本地完成，服务器只负责把文件原样送过来。

### 核心独特亮点

#### 1. 三引擎自动分流

| 片源 / 使用场景 | 自动选择 | 说明 |
| :--- | :--- | :--- |
| 4K DoVi P7 / TrueHD Atmos / DTS:X 原盘 | **AetherEngine** | 本地转换杜比视界 Profile 7（MEL/FEL）、TrueHD / DTS:X 对象渲染、原生 SMB 与高码率回环 |
| 重度 ASS/SSA 特效字幕番剧 | **MPVKit (libass)** | 完整特效字幕、多格式封装、PGS/VobSub 位图字幕与启动容灾回退 |
| 常规 H.264/HEVC MP4、HLS、系统兼容流 | **AVPlayer** | 系统原生解码与流畅起播 |

用户可在设置中查看路由原因或手动指定引擎。

#### 2. 全代际 Apple TV 4K 实机自适应

| 设备 | 芯片 | 杜比视界 P7 默认 | 空间音频默认 | 说明 |
| :--- | :--- | :--- | :--- | :--- |
| Apple TV 4K（第 1 代，`AppleTV6,2`） | 3 核 A10X | **DV 8.1 硬件直通**（RPU 重写，零画面解码开销） | **7.1.4 对象渲染**（TrueHD / DTS:X → 12ch `ipcm` → Dolby MAT） | 实测约 80Mbps DoVi P7 原盘 + TrueHD 7.1.4 可维持约 1.0x；FEL 曲线折叠可按需手动开启，启动阶段会有建曲线 CPU 峰值 |
| Apple TV 4K（第 2/3 代，A12 / A15） | A12 / A15 | **FEL 曲线折叠**（按场景把 FEL 亮度残差折叠进 P8.1 RPU） | **7.1.4 对象渲染** | 保留 FEL 残差提升，同时走系统原生 DV 管线 |

- 硬件代际在运行时通过 `sysctl hw.machine` 识别；Debug 构建可用 `FP_SIMULATE_MACHINE` 覆盖机型做测试。
- 空间音频渲染需要构建时保留 AetherEngine 的 `TrueHDObjectAudio` / `DTSXObjectAudio` 两个 package trait；本仓库默认开启，诊断构建说明见下文。

#### 3. 现代媒体服零转码兼容

- 原生适配 **Jellyfin 12.4+** 的严格 `Authorization: MediaBrowser Token="…"` 鉴权；媒体流、外挂字幕与图片请求不再使用已废弃的裸 `?api_key=`，避免 `HTTP 401` 黑屏。
- 全程建议 **DirectPlay**：Jellyfin 账号关闭服务端转码后，播放器直接拉取静态文件与 206 Range 分块。
- 播放会话上报补齐 `AudioStreamIndex` / `SubtitleStreamIndex`，后端面板与日志能准确看到当前选中的 TrueHD / PGS 轨道。
- 支持 SMB2/SMB3、WebDAV、Emby、Jellyfin 与任意 HTTP(S)/SMB 直链；本地海报文件夹也可直连播放。

### 两种零门槛安装方式

#### 方式 A：免 Xcode（Windows / macOS 普通用户）

1. 打开 [GitHub Releases](https://github.com/fwordnvidia/freedom-player/releases)，下载最新的 `FreedomPlayer-tvOS-unsigned.ipa`。
2. 在电脑上安装 **Sideloadly**，准备一个免费个人 Apple ID。
3. 确保 Apple TV 与电脑在同一局域网；在 Apple TV 上开启 **开发者模式**（设置 → 系统 → 开发者，需先用 Mac/Xcode 或 Apple Configurator 触发一次配对）。
4. 将 `.ipa` 拖入 Sideloadly，填写个人 Apple ID，在设备列表中选择你的 Apple TV（Wi-Fi），点击 Start 侧载。
5. 免费证书通常 7 天有效，到期后用 Sideloadly 重新签名安装即可；更新版本请直接覆盖安装。

> 未签名 `.ipa` 不含任何开发者凭据。免费 Apple ID 只能侧载到自己的设备，不能用于 App Store 分发。

#### 方式 B：开发者源码一键刷机（工作区零污染）

```bash
git clone https://github.com/fwordnvidia/freedom-player.git
cd freedom-player
cp .env.local.example .env.local
# 编辑 .env.local，只填写自己的 Team ID、Bundle ID 与 Apple TV UDID
./scripts/install-tvos.sh
```

脚本会自动：

- 校验 AetherEngine 的四个 package traits（`TrueHDObjectAudio`、`DTSXObjectAudio`、`DualLayerDolbyVision`、`DolbyVisionFelCurves`）仍然开启；
- 用命令行参数临时注入签名信息编译 `Release-appletvos`，不把手写凭据写入任何受 Git 跟踪的文件；
- 调用 `xcrun devicectl device install app` 安装到指定 Apple TV，并尝试拉起应用。

`.env.local` 已被 `.gitignore` 忽略。也可以直接通过同名环境变量传入 `FP_TEAM_ID`、`FP_BUNDLE_ID`、`FP_DEVICE_UDID`。

### 电视与 Apple TV 黄金设置指南

#### 必开系统开关

在 Apple TV 上前往：

**设置 → 视频和音频 → 匹配内容**

- 开启 **匹配动态范围**（让电视在 SDR / HDR10 / Dolby Vision 之间自动切换）
- 开启 **匹配帧速率**（让 23.976 / 24 / 25 / 50 / 59.94 内容按源切换）

日常桌面建议设为 **4K SDR**，避免主界面菜单因为不同影视内容反复切黑屏；播放时由播放器通过 `avDisplayManager` 发出显示准则。播放器设置页的 **音画体检** 会实时显示当前系统匹配开关，并提供回音壁握手强制声明入口。

#### FAQ 1：为什么索尼 / LG 电视点亮杜比视界后，信号详情显示 `RGB 8-bit`？

这是 HDMI **TV-Led 杜比视界隧道封装（RGB Tunneling）** 的正常现象。播放器通过 HDMI 送出的是 24bpp 的 8-bit RGB 外壳，外壳内封装着 12-bit YCbCr 4:2:2 画面与动态 RPU 元数据；电视本机画质芯片负责解开隧道并还原 12-bit 画面。看到 `RGB 8-bit` 同时点亮 `Dolby Vision`，恰恰说明满血 TV-Led 握手成功，并非降级。

#### FAQ 2：索尼等 TV-Led 电视播放 DoVi Profile 7 FEL 原盘，该选“自动 / 曲线折叠”还是“双层合成”？

- **默认 / 自动**：A10X 机型走 DV 8.1 硬件直通；A12 / A15 机型走 **FEL 曲线折叠**。两者最终都由系统原生杜比视界管线和显示准则输出，推荐 TV-Led 电视使用。
- **曲线折叠**：把 FEL 增强层的亮度残差按场景折叠进 P8.1 RPU 曲线，保留更多高光细节；AppleTV6,2 已能满速运行，但启动前 30 秒会有建曲线 CPU 峰值。
- **双层合成**：由 AetherEngine 软件解出基础层 + 增强层做 12-bit 合成。它更适合实验或特定 LLDV 场景；部分 TV-Led 电视在 tvOS 的 EDR 探针上不返回 HDR 读数，此时电视可能已通过显示准则点亮杜比视界容器，但应用内 `$videoFormat` 会保守读为 SDR。遇到这种情况，建议切回“自动”或“曲线折叠”获得原生比特流直出。

#### FAQ 3：反向代理下播放 4K 原盘卡顿怎么办？

Nginx / Caddy 默认会缓冲媒体响应，导致大块 Range 请求延迟。请为媒体路径关闭代理缓冲，例如 Nginx：

```nginx
location /Videos/ {
    proxy_buffering off;
    proxy_request_buffering off;
    proxy_http_version 1.1;
    proxy_set_header Authorization $http_authorization;
    proxy_set_header Range $http_range;
    proxy_set_header If-Range $http_if_range;
}
```

Jellyfin 12.4 的媒体端点只认 `Authorization: MediaBrowser ...`，请确保反向代理转发该请求头，并去掉 URL 中的旧 `api_key`。

### 项目来源与开源致谢

Freedom Player 并非从零造轮子，而是站在众多优秀开源项目的肩膀上整合打磨而成。完整版本、许可证与源码获取指引见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)，整体协议见 [LICENSE](LICENSE)。

- **[AetherEngine](https://github.com/superuser404notfound/AetherEngine) 7.83.1**（Vincent Herbst）：tvOS 播放内核，提供杜比视界 Profile 7 转换、FEL 曲线折叠、TrueHD / DTS:X 空间音频渲染、高码率回环与原生 SMB。许可证：**LGPL-3.0 with Apple Store / DRM Exception**。
- **[FFmpegBuild](https://github.com/superuser404notfound/FFmpegBuild) 4.1.4**（FFmpeg contributors / Vincent Herbst 打包）：FFmpeg 解复用、解码动态库与 tvOS 构建补丁。许可证：**LGPL-2.1-or-later**。
- **[LibTrueHD](https://github.com/superuser404notfound/LibTrueHD) 3.2.1**（truehdd / Quick104 / Vincent Herbst）：TrueHD / Dolby Atmos 解码与对象音频元数据解析。许可证：**MIT**，并包含 truehdd / oamd 的 **Apache-2.0 NOTICE**。
- **[LibDovi](https://github.com/superuser404notfound/LibDovi) 2.2.0**（quietvoid / dovi_tool / Vincent Herbst）：Dolby Vision RPU 解析、Profile 7 转换与重写。许可证：**MIT**（上游 dovi_tool 为 MIT / Apache-2.0 双许可）。
- **[MPVKit](https://github.com/mpvkit/MPVKit) 1.1.0-n9.0.2**（MPVKit contributors）：libmpv、libass、FFmpeg、MoltenVK 等复杂字幕与兼容播放管线。本仓库使用 **MPVKit-GPL** 产品，按 **GPL-3.0** 分发。
- **[SMBClient](https://github.com/kishikawakatsumi/SMBClient) 0.3.1**（Kishikawa Katsumi）：纯 Swift SMB2 / SMB3 客户端。许可证：**MIT**。
- **[Jellyfin](https://jellyfin.org) 与 [Swiftfin](https://github.com/jellyfin/Swiftfin)** 社区：媒体服务器 API 规范、Jellyfin 12.4 严格鉴权行为与交互设计启发。
- **[BlurHash](https://github.com/woltapp/blurhash)**（Wolt）：模糊图占位算法的公开规范；本项目按其规范实现解码器。

### 开发与验证

```bash
# 核心逻辑单元测试（macOS / Linux）
swift test

# tvOS 模拟器编译（Apple Silicon）
xcodebuild -project TVPlayer.xcodeproj -scheme TVPlayer \
  -destination 'platform=tvOS Simulator,name=Apple TV 4K (3rd generation)' \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO build
```

#### Xcode 26.6 构建兼容补丁

GitHub Actions 与 `scripts/install-tvos.sh` 会在构建前应用 `patches/aetherengine-7.83.1-typecheck.patch`，把 AetherEngine 诊断辅助代码中的一条过长表达式拆成等价写法，避免 Swift 类型检查超时。补丁不改变播放路径或运行时行为。

#### 诊断构建（必须保留四个 AetherEngine package traits）

需要启用 `FP_DIAG_STDOUT` / `FP_SIMULATE_MACHINE` 等 `#if DEBUG` 钩子时，**必须把 `-DDEBUG` 追加到 `OTHER_SWIFT_FLAGS`**，不要覆盖 `SWIFT_ACTIVE_COMPILATION_CONDITIONS`：

```bash
xcodebuild -project TVPlayer.xcodeproj -scheme TVPlayer \
  -configuration Release \
  -destination 'platform=tvOS,id=YOUR_APPLE_TV_UDID' \
  DEVELOPMENT_TEAM=YOUR_APPLE_TEAM_ID \
  PRODUCT_BUNDLE_IDENTIFIER=com.example.freedomplayer \
  OTHER_SWIFT_FLAGS='$(inherited) -DDEBUG' build
```

覆盖 `SWIFT_ACTIVE_COMPILATION_CONDITIONS` 会替换 AetherEngine 包注入的 `TrueHDObjectAudio`、`DTSXObjectAudio`、`DualLayerDolbyVision`、`DolbyVisionFelCurves` 条件，导致诊断包误报“未编译这些能力”。正式 Release 构建不要追加 `-DDEBUG`。

### 命令速查：诊断日志开关

| 环境变量 | 作用 |
| :--- | :--- |
| `FP_DIAG_STDOUT=1` | 把 `[FP-Diag]` / AetherEngine 诊断日志输出到控制台 |
| `FP_SIMULATE_MACHINE=AppleTV6,2` | Debug 下覆盖设备型号，用于测试 A10X 低算力分流 |
| `FP_DEBUG_SERVER_URL` / `FP_DEBUG_TOKEN` | 仅 Debug 使用，配合自动直达播放页联调；Release 二进制不包含 |
| `FP_DEBUG_AUTOPLAY_ITEM_ID` / `FP_DEBUG_START_SECONDS` | 仅 Debug 使用，自动打开指定条目与起始位置 |
| `FP_DEBUG_FORCE_SUB_CODEC` | 仅 Debug 使用，强制选择指定字幕编码测试 |
| `FP_DEBUG_KEEP_CONTROLS=1` | 仅 Debug 使用，保持播放器控件常显 |

### 常见误区

- **“杜比视界 P7 必须服务端转成 8.1 才能播。”** 不需要。A10X 默认本地重写 RPU 并走硬件直通；A12 / A15 可启用 FEL 曲线折叠。
- **“设置里选了双层合成，电视就一定是真 12-bit 输出。”** 不一定。TV-Led 面板的 EDR 探针与软件合成路径存在系统限制，播放器会在徽章与体检面板中如实显示当前运行态。
- **“`DirectPlay` 就是没做任何处理。”** 服务端不转码不代表客户端不处理；杜比视界 P7 转换、TrueHD 对象渲染与字幕排版都在 Apple TV 本地完成。

### 开源协议

本项目整体按 **GNU General Public License v3.0（GPL-3.0）** 发布，详见 [LICENSE](LICENSE)。第三方组件与参考项目见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

---

## English

### Why another Apple TV player?

Three familiar trade-offs have held tvOS media players back:

1. **mpv-based players handle stylized ASS subtitles well, but often cannot light up native TV-Led Dolby Vision or Dolby MAT Atmos.** You get the subtitles, but the TV's Dolby pipeline and the soundbar's object-audio rendering stay unused.
2. **Native loopback players can light up Dolby Vision and Atmos, but struggle with heavy ASS/SSA effects.** Overlapping text, wrong anchors and missing fonts force a choice between picture quality and subtitle quality.
3. **First-generation Apple TV 4K (3-core A10X) can be overloaded by Dolby Vision conversion plus spatial-audio decoding.** When local segment production drops below 1.0x, video stalls and HDMI audio drops out.

**Freedom Player refuses that trade-off.** It routes each title to the best of three engines: AetherEngine for 4K DoVi Profile 7 and lossless spatial audio, MPVKit (libass) for heavy effect subtitles, and AVPlayer for everyday streams. Decoding, Profile 7 conversion and TrueHD 7.1.4 rendering all happen on Apple TV; the server only sends the original file.

### Highlights

#### Three-engine routing

| Source / scenario | Automatic choice | Notes |
| :--- | :--- | :--- |
| 4K DoVi P7 / TrueHD Atmos / DTS:X remux | **AetherEngine** | Local Profile 7 handling (MEL/FEL), TrueHD / DTS:X object rendering, native SMB, high-bitrate loopback |
| Heavy ASS/SSA effect subtitles | **MPVKit (libass)** | Full subtitle effects, multi-format support, PGS/VobSub, startup fallback |
| Everyday H.264/HEVC MP4, HLS, system-friendly streams | **AVPlayer** | Native system playback with fast startup |

The Settings page reports the routing reason and allows forcing a specific engine.

#### Automatic tuning across Apple TV 4K generations

| Device | SoC | Default DoVi P7 path | Default spatial audio | Notes |
| :--- | :--- | :--- | :--- | :--- |
| Apple TV 4K (1st gen, `AppleTV6,2`) | 3-core A10X | **DV 8.1 hardware passthrough** (RPU rewrite, no picture decode) | **7.1.4 object rendering** (TrueHD / DTS:X → 12ch `ipcm` → Dolby MAT) | Around 80Mbps DoVi P7 + TrueHD 7.1.4 sustains ~1.0x in testing; FEL Curve Fold is available manually but has a startup CPU peak while fitting curves |
| Apple TV 4K (2nd/3rd gen, A12 / A15) | A12 / A15 | **FEL Curve Fold** (per-scene luma residual folded into P8.1 RPU) | **7.1.4 object rendering** | Preserves FEL refinement while staying on the native DV pipeline |

- Hardware generation is detected at runtime via `sysctl hw.machine`; Debug builds can override it with `FP_SIMULATE_MACHINE`.
- Spatial rendering requires AetherEngine's `TrueHDObjectAudio` / `DTSXObjectAudio` package traits, enabled by default in this repository.

#### Zero-transcode compatibility with modern media servers

- Native **Jellyfin 12.4+** authentication using `Authorization: MediaBrowser Token="…"`. Media streams, sidecar subtitles and images no longer send the removed bare `?api_key=` query, avoiding HTTP 401 failures.
- Designed for **DirectPlay**: with server-side transcoding disabled on the account, the player pulls static files and HTTP 206 ranges directly.
- Session reports include `AudioStreamIndex` and `SubtitleStreamIndex`, so server dashboards show the actual TrueHD / PGS selection.
- Supports SMB2/SMB3, WebDAV, Emby, Jellyfin and direct HTTP(S)/SMB URLs, including local poster-folder playback.

### Installation

#### Option A: No Xcode (Windows / macOS)

1. Download the latest `FreedomPlayer-tvOS-unsigned.ipa` from [GitHub Releases](https://github.com/fwordnvidia/freedom-player/releases).
2. Install **Sideloadly** and prepare a free personal Apple ID.
3. Keep Apple TV and the computer on the same LAN. Enable **Developer Mode** on Apple TV (Settings → System → Developer; a first-time pairing with a Mac/Xcode or Apple Configurator may be required).
4. Drag the `.ipa` into Sideloadly, enter your Apple ID, select your Apple TV (Wi-Fi), then click Start.
5. Free certificates normally last 7 days; re-sign with Sideloadly after expiry. New versions can be installed over the old one.

> The unsigned IPA contains no developer credentials. A free Apple ID can only sideload to your own devices.

#### Option B: Developer one-command install

```bash
git clone https://github.com/fwordnvidia/freedom-player.git
cd freedom-player
cp .env.local.example .env.local
# Fill in your own team ID, bundle ID and Apple TV UDID
./scripts/install-tvos.sh
```

The script:

- verifies that AetherEngine's four package traits are still enabled (`TrueHDObjectAudio`, `DTSXObjectAudio`, `DualLayerDolbyVision`, `DolbyVisionFelCurves`);
- builds `Release-appletvos` with signing values passed on the command line, so no credentials are written to tracked files;
- installs the app with `xcrun devicectl device install app` and attempts to launch it.

`.env.local` is ignored by Git. The same values can be supplied as `FP_TEAM_ID`, `FP_BUNDLE_ID` and `FP_DEVICE_UDID`.

### Recommended TV and Apple TV settings

Enable both switches under **Settings → Video and Audio → Match Content**:

- **Match Dynamic Range**
- **Match Frame Rate**

Keep the Apple TV home screen at **4K SDR** so menus do not flicker while content switches modes. The in-app **A/V Check** panel reports the live matching state and offers a forced DV panel declaration for soundbar handshake issues.

#### FAQ 1: Why does the TV show `RGB 8-bit` while Dolby Vision is active?

That is the normal HDMI **TV-Led RGB Tunneling** transport. The link carries a 24bpp 8-bit RGB shell containing 12-bit YCbCr 4:2:2 picture data and dynamic RPU metadata. The TV's own picture processor unwraps it. Seeing `RGB 8-bit` together with `Dolby Vision` means TV-Led handshaking succeeded — not that the picture was downgraded.

#### FAQ 2: For a DoVi Profile 7 FEL remux on a Sony/LG TV-Led display, should I choose Auto / Curve Fold or Dual Layer?

- **Auto** uses DV 8.1 hardware passthrough on A10X and **FEL Curve Fold** on A12/A15. Both stay on the system's native Dolby Vision pipeline and are recommended for TV-Led displays.
- **Curve Fold** folds FEL luma residuals into the P8.1 RPU per scene. It runs at full speed on AppleTV6,2, but fitting curves can create a startup CPU peak.
- **Dual Layer** performs software 12-bit composition of base + enhancement layers. It is intended for experiments and specific LLDV setups; on some TV-Led displays tvOS EDR probes do not report HDR headroom, so the TV may light the Dolby Vision container while the app's `$videoFormat` conservatively reads SDR. Switch back to Auto / Curve Fold for native bitstream output in that case.

#### FAQ 3: 4K remux stutters behind a reverse proxy?

Disable proxy buffering for media paths. For Nginx:

```nginx
location /Videos/ {
    proxy_buffering off;
    proxy_request_buffering off;
    proxy_http_version 1.1;
    proxy_set_header Authorization $http_authorization;
    proxy_set_header Range $http_range;
    proxy_set_header If-Range $http_if_range;
}
```

Jellyfin 12.4 media endpoints expect `Authorization: MediaBrowser ...`; preserve that header and remove legacy `api_key` query parameters.

### Origins and acknowledgements

Freedom Player stands on the shoulders of many open-source projects. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for exact versions, copyright notices and source links, and [LICENSE](LICENSE) for the project license.

- **[AetherEngine](https://github.com/superuser404notfound/AetherEngine) 7.83.1** (Vincent Herbst): tvOS playback core for Dolby Vision Profile 7 conversion, FEL Curve Fold, TrueHD / DTS:X rendering, high-bitrate loopback and native SMB. License: **LGPL-3.0 with Apple Store / DRM Exception**.
- **[FFmpegBuild](https://github.com/superuser404notfound/FFmpegBuild) 4.1.4** (FFmpeg contributors; packaged by Vincent Herbst): FFmpeg demux/decode frameworks and tvOS build patches. License: **LGPL-2.1-or-later**.
- **[LibTrueHD](https://github.com/superuser404notfound/LibTrueHD) 3.2.1** (truehdd / Quick104 / Vincent Herbst): TrueHD / Dolby Atmos decoding and object-audio metadata. License: **MIT**, with **Apache-2.0 NOTICE** attribution for truehdd / oamd.
- **[LibDovi](https://github.com/superuser404notfound/LibDovi) 2.2.0** (quietvoid / dovi_tool / Vincent Herbst): Dolby Vision RPU parsing, Profile 7 conversion and rewriting. License: **MIT** (upstream dovi_tool is MIT / Apache-2.0).
- **[MPVKit](https://github.com/mpvkit/MPVKit) 1.1.0-n9.0.2**: libmpv, libass, FFmpeg and related libraries for complex subtitles and compatibility playback. This project uses **MPVKit-GPL**, distributed under **GPL-3.0**.
- **[SMBClient](https://github.com/kishikawakatsumi/SMBClient) 0.3.1** (Kishikawa Katsumi): pure Swift SMB2 / SMB3 client. License: **MIT**.
- **[Jellyfin](https://jellyfin.org) and [Swiftfin](https://github.com/jellyfin/Swiftfin)**: media-server API specifications, Jellyfin 12.4 authentication behavior and interaction inspiration.
- **[BlurHash](https://github.com/woltapp/blurhash)** (Wolt): public specification for blurry image placeholders; this project implements its decoder.

### Development

```bash
swift test

xcodebuild -project TVPlayer.xcodeproj -scheme TVPlayer \
  -destination 'platform=tvOS Simulator,name=Apple TV 4K (3rd generation)' \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO build
```

#### Xcode 26.6 build compatibility patch

GitHub Actions and `scripts/install-tvos.sh` apply `patches/aetherengine-7.83.1-typecheck.patch` before building. The patch splits a long diagnostic-helper expression in AetherEngine into equivalent statements to avoid a Swift type-check timeout. It does not change playback behavior.

#### Diagnostic builds (keep AetherEngine package traits)

Append `-DDEBUG` through `OTHER_SWIFT_FLAGS`; do not override `SWIFT_ACTIVE_COMPILATION_CONDITIONS`:

```bash
xcodebuild -project TVPlayer.xcodeproj -scheme TVPlayer \
  -configuration Release \
  -destination 'platform=tvOS,id=YOUR_APPLE_TV_UDID' \
  DEVELOPMENT_TEAM=YOUR_APPLE_TEAM_ID \
  PRODUCT_BUNDLE_IDENTIFIER=com.example.freedomplayer \
  OTHER_SWIFT_FLAGS='$(inherited) -DDEBUG' build
```

Overriding `SWIFT_ACTIVE_COMPILATION_CONDITIONS` replaces the trait defines (`TrueHDObjectAudio`, `DTSXObjectAudio`, `DualLayerDolbyVision`, `DolbyVisionFelCurves`) and makes the build report those capabilities as missing. Release builds must not append `-DDEBUG`.

| Environment variable | Purpose |
| :--- | :--- |
| `FP_DIAG_STDOUT=1` | Mirror `[FP-Diag]` / AetherEngine diagnostics to stdout |
| `FP_SIMULATE_MACHINE=AppleTV6,2` | Debug-only hardware override for A10X routing tests |
| `FP_DEBUG_SERVER_URL` / `FP_DEBUG_TOKEN` | Debug-only direct-play test hooks; absent from Release binaries |
| `FP_DEBUG_AUTOPLAY_ITEM_ID` / `FP_DEBUG_START_SECONDS` | Debug-only auto-open an item at a start position |
| `FP_DEBUG_FORCE_SUB_CODEC` | Debug-only force a subtitle codec |
| `FP_DEBUG_KEEP_CONTROLS=1` | Debug-only keep player controls visible |

### License

Freedom Player is released under **GNU General Public License v3.0 (GPL-3.0)**. See [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
