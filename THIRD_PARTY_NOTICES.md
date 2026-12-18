# Third-Party Notices / 第三方组件与致谢

Freedom Player is distributed under **GNU GPL v3.0** (see [LICENSE](LICENSE)). The application links or references the third-party components below. Each component remains under its own license. Source code, build scripts and license texts are available from the linked upstream repositories.

本应用整体按 **GPL-3.0** 发布，但下列上游组件仍遵循各自许可证。所有版本号与本仓库 `Package.resolved` / `project.yml` 的锁定值一致。

## 1. Runtime dependencies / 运行时依赖

### AetherEngine — 7.83.1

- **Project**: https://github.com/superuser404notfound/AetherEngine
- **Author / copyright**: Copyright (C) 2026 Vincent Herbst
- **License**: GNU Lesser General Public License v3.0 with the Apple Store / DRM Exception (full text and exception: https://github.com/superuser404notfound/AetherEngine/blob/main/LICENSE)
- **Used for**: tvOS playback core, Dolby Vision Profile 7 conversion and FEL Curve Fold, TrueHD / DTS:X object audio rendering, high-bitrate loopback/HLS production, subtitle decoding, and SMB integration via `AetherEngineSMB`.
- **Source availability**: source is published in the upstream repository at tag `7.83.1`. The packaged binary is a dynamic library embedded in the app, which permits relinking as required by the LGPL.

### FFmpegBuild — 4.1.4

- **Project**: https://github.com/superuser404notfound/FFmpegBuild
- **Upstream**: https://github.com/FFmpeg/FFmpeg (FFmpeg contributors)
- **Packaging / copyright**: Vincent Herbst and FFmpegBuild contributors
- **License**: GNU Lesser General Public License v2.1 or later (LGPL-2.1-or-later); the repository includes the LGPL-2.1 text and per-component notices in `LICENSES/`.
- **Used for**: `AetherLibavcodec`, `AetherLibavformat`, `AetherLibavutil`, `AetherLibswresample`, `AetherLibswscale`, `AetherLibavfilter`, dav1d/zimg/zvbi backends and tvOS build patches.
- **Source availability**: upstream FFmpeg source plus the patches and `build.sh` published in FFmpegBuild; binaries are dynamic frameworks embedded in the app.

### LibTrueHD — 3.2.1

- **Project**: https://github.com/superuser404notfound/LibTrueHD
- **Decoder upstream**: https://github.com/truehdd/truehdd and https://github.com/truehdd/oamd
- **Copyright / authors**: Copyright (c) 2026 Quick104; packaging changes Copyright (c) 2026 Vincent Herbst; truehdd and oamd Copyright Rainbaby and the truehdd contributors.
- **License**: packaging and C API under MIT (https://github.com/superuser404notfound/LibTrueHD/blob/main/LICENSE); `truehd` and `oamd` crates under Apache License 2.0 (https://github.com/superuser404notfound/LibTrueHD/blob/main/LICENSE-APACHE).
- **Used for**: C-callable TrueHD / Dolby Atmos decoding including the bed, dynamic objects and OAMD metadata, rendered by AetherEngine into Dolby MAT-compatible speaker beds.
- **Apache-2.0 NOTICE attribution**: see Section 3 below, reproduced from the upstream `NOTICE` file.

### LibDovi — 2.2.0

- **Project**: https://github.com/superuser404notfound/LibDovi
- **Upstream library**: https://github.com/quietvoid/dovi_tool (`dolby_vision` Rust crate)
- **Packaging / copyright**: Copyright (c) 2026 Vincent Herbst (packaging and build scripts); upstream dovi_tool contributors.
- **License**: packaging under MIT (https://github.com/superuser404notfound/LibDovi/blob/main/LICENSE); upstream libdovi is dual-licensed MIT / Apache-2.0 and is consumed here under the MIT option.
- **Used for**: Dolby Vision RPU parsing, Profile 7 to Profile 8.1 conversion and RPU rewriting.

### MPVKit — 1.1.0-n9.0.2 (MPVKit-GPL product)

- **Project**: https://github.com/mpvkit/MPVKit
- **License**: The package source is LGPL-3.0; this project links the **MPVKit-GPL** product, which MPVKit's README and Package.swift identify as GPL-3.0. The combined Freedom Player distribution is therefore GPL-3.0.
- **Used for**: libmpv, libass, FFmpeg GPL builds, MoltenVK and related libraries for complex ASS/SSA subtitles, PGS/VobSub and compatibility playback.
- **Source availability**: MPVKit build scripts, prerebuilt binaries and upstream source links are published in the MPVKit repository. Upstream components include:
  - mpv — GPL-2.0-or-later (https://github.com/mpv-player/mpv)
  - FFmpeg — GPL builds (https://github.com/FFmpeg/FFmpeg)
  - libass — ISC (https://github.com/libass/libass)
  - FreeType — FTL / GPLv2 (https://github.com/freetype/freetype)
  - FriBidi — LGPL-2.1-or-later (https://github.com/fribidi/fribidi)
  - HarfBuzz — MIT (https://github.com/harfbuzz/harfbuzz)
  - libplacebo — LGPL-2.1-or-later (https://github.com/haasn/libplacebo)
  - MoltenVK — Apache-2.0 (https://github.com/KhronosGroup/MoltenVK)
  - dav1d — BSD-2-Clause (https://github.com/videolan/dav1d)
  - libbluray — LGPL-2.1-or-later (https://code.videolan.org/videolan/libbluray)
  - libuchardet — LGPL-2.1-or-later (https://github.com/BYVoid/uchardet)
  - libunibreak — zlib (https://github.com/adah1972/libunibreak)
  - Samba libsmbclient (GPL build only) — LGPL-3.0 / GPL-3.0 as declared by Samba (https://www.samba.org)
- **Complete upstream notices**: see the MPVKit repository and each upstream project. The GPL obligations of MPVKit-GPL apply to the combined distribution.

### SMBClient — 0.3.1

- **Project**: https://github.com/kishikawakatsumi/SMBClient
- **Copyright**: Copyright (c) 2024 Kishikawa Katsumi
- **License**: MIT (https://github.com/kishikawakatsumi/SMBClient/blob/main/LICENSE)
- **Used for**: pure-Swift SMB2 / SMB3 authentication and share browsing.

## 2. Protocol / design references / 协议与设计参考

These projects are not linked as binary dependencies unless noted above, but their public specifications, API conventions or interaction patterns informed Freedom Player.

### Jellyfin

- **Project**: https://github.com/jellyfin/jellyfin
- **License**: GPL-2.0 (https://github.com/jellyfin/jellyfin/blob/master/LICENSE)
- **Reference**: media server API endpoints, JSON model shape, Jellyfin 12.4 `Authorization: MediaBrowser Token="…"` authentication behavior, playback session reporting, and user-facing interaction conventions.

### Swiftfin

- **Project**: https://github.com/jellyfin/Swiftfin
- **License**: MPL-2.0 (https://github.com/jellyfin/Swiftfin/blob/main/LICENSE)
- **Reference**: Apple-platform Jellyfin client interaction design, library browsing patterns and BlurHash usage convention, as noted in source comments.

### BlurHash

- **Specification / project**: https://github.com/woltapp/blurhash
- **Author**: Wolt
- **License**: MIT (https://github.com/woltapp/blurhash/blob/master/LICENSE)
- **Reference**: public BlurHash specification. Freedom Player's `Sources/Core/BlurHash.swift` is an independent pure-Swift decoder for the published format.

### Other protocol knowledge

Jellyfin / Emby media endpoints, WebDAV `PROPFIND`, SMB2/SMB3 and HTTP range semantics are public protocols. No proprietary code from third-party players is bundled.

## 3. Apache-2.0 NOTICE — LibTrueHD

The following attribution is reproduced from the upstream `LibTrueHD/NOTICE` file:

```text
LibTrueHD (truehd-atmos-ffi)
C API and Apple packaging of a Dolby TrueHD / Dolby Atmos decoder.

This product includes software from the truehdd project
(https://github.com/truehdd/truehdd): the `truehd` crate (TrueHD/MLP parser and decoder),
Copyright Rainbaby and the truehdd contributors, licensed under the Apache License, Version 2.0.
It is built from https://github.com/superuser404notfound/truehdd, commit
33bae1657ceb25b5fe0347f42c544c3414e2760e: upstream commit
02d29cd0 with performance changes by harletty (https://github.com/harletty/truehdd,
branch fix/huffman-tree-build-memory), which include the change submitted upstream as
truehdd/truehdd#42, and a parser option and a build feature that discard matrix interpolation values.

This product includes the `oamd` crate 0.1.0 (https://github.com/truehdd/oamd), the object
audio metadata parser used by `truehd`, Copyright Rainbaby, licensed under the Apache License,
Version 2.0.

The static library also contains, compiled in, the Rust standard library and these crates,
each available under the MIT license or the Apache License, Version 2.0 (memchr: the MIT
license or the Unlicense): anyhow, bitstream-io, log, memchr, no_std_io2, thiserror.

The truehd and oamd crates are compiled into the static library; their license, the Apache
License, Version 2.0, is in LICENSE-APACHE.

The code in this directory (src/, include/, harness/, tests/, examples/, build.sh) is licensed
under the MIT license; see LICENSE. It frames access units itself, following the
validation rules of truehd::process::extract::Extractor, and computes object metadata update
times per ETSI TS 103 420 clause 5.3.

Dolby, Dolby Atmos and Dolby TrueHD are trademarks of Dolby Laboratories. This software is not
affiliated with or endorsed by Dolby Laboratories.
```

The full Apache License, Version 2.0 text is available at https://www.apache.org/licenses/LICENSE-2.0 and in the upstream `LibTrueHD/LICENSE-APACHE`.

## 4. LGPL / GPL compliance notes

- The app embeds the relevant libraries as **dynamic frameworks**, allowing users to replace those libraries and relink as required by the LGPL.
- The corresponding source for AetherEngine, FFmpegBuild, LibTrueHD, LibDovi, MPVKit and SMBClient is available from the linked repositories at the pinned versions.
- Freedom Player's own source is available at https://github.com/fwordnvidia/freedom-player under GPL-3.0.
- No warranty is provided; see the GPL-3.0 and upstream licenses for details.

## 5. Trademarks

Dolby, Dolby Vision, Dolby Atmos, Dolby TrueHD and the double-D symbol are trademarks of Dolby Laboratories. Apple TV, tvOS, Apple, SMB and other names are trademarks of their respective owners. Freedom Player is not affiliated with or endorsed by Dolby Laboratories, Apple, Jellyfin, or any other upstream project.
