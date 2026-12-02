# 第三方组件与许可

本项目在运行时使用以下第三方组件。各组件版权归其作者所有，遵循各自许可证。
许可证全文随 APK 放在 `assets/licenses/`，源码仓库对应 `LICENSES/` 与 `third_party/`。

## 本项目

- 名称：Smart Unlock（蓝牙设备解锁）
- 许可证：BSD-3-Clause
- 版权：Copyright (c) 2026, ynhyttmy
- 全文：`assets/licenses/LICENSE-BSD-3-Clause.txt`（源码仓库根目录 `LICENSE`）

## 运行时组件

| 组件 | 版本/来源 | 许可证 | 版权 | 全文 |
|---|---|---|---|---|
| Shizuku-API | `dev.rikka.shizuku:api:13.1.5`（含 provider/aidl/shared） | MIT | Copyright (c) 2021 RikkaW | `MIT-Shizuku-API.txt` |
| Shizuku（代码参考） | https://github.com/RikkaApps/Shizuku | Apache-2.0 | RikkaApps | `Apache-2.0.txt` |
| Android Debug Bridge / adb | AOSP；Termux `android-tools 37.0.0p1-3` 构建 | Apache-2.0 | Copyright (c) 2006-2009, The Android Open Source Project | `Apache-2.0.txt`、`NOTICE-adb.txt` |
| libusb | 静态链接进 `libadb.so`；来源见 `third_party/libusb/` | LGPL-2.1 | libusb developers | `LGPL-2.1.txt`、`NOTICE-libusb.txt` |
| Abseil | `libabsl_*.so` | Apache-2.0 | Google | `Apache-2.0.txt` |
| Protobuf | `libprotobuf.so`、`libutf8_range.so`、`libutf8_validity.so` | BSD-3-Clause | Copyright 2008 Google Inc. | `BSD-3-Clause-Protobuf.txt` |
| Brotli | `libbrotli*.so` | MIT | Copyright (c) 2009, 2010, 2013-2016 by the Brotli Authors | `MIT-Brotli.txt` |
| fmt | `libfmt.so` | MIT | Copyright (c) 2012 - present, Victor Zverovich and {fmt} contributors | `MIT-fmt.txt` |
| LZ4 | `liblz4.so`（`lib` 目录） | BSD-2-Clause | Yann Collet | `BSD-2-Clause-LZ4.txt` |
| PCRE2 | `libpcre2-*.so` | BSD-3-Clause WITH PCRE2-exception | PCRE2 Project | `BSD-3-Clause-PCRE2.txt` |
| zstd | `libzstd.so.1` | BSD-3-Clause | Meta Platforms, Inc. and affiliates | `BSD-3-Clause-zstd.txt` |
| zlib | `libz.so.1` | Zlib | Jean-loup Gailly and Mark Adler | `Zlib.txt` |
| libc++ | `libc++_shared.so` | Apache-2.0 WITH LLVM-exception | LLVM Project | `Apache-2.0-LLVM-exception-libc++.txt` |
| BoringSSL | 静态链入 `libadb.so` | Apache-2.0；Go 部分 BSD-3 | Google；Go Authors | `Apache-2.0.txt`、`BSD-3-Clause-BoringSSL-Go.txt` |

> LZ4 上游 LICENSE 规定：`lib` 目录为 BSD-2-Clause，其余文件为 GPL-2.0-or-later。本项目分发的是 `liblz4.so`，按 BSD-2-Clause 处理。
>
> zstd 上游为 BSD-3-Clause / GPL-2.0 双许可，本项目选择 BSD-3-Clause。

## 仅外链，未打包

| 项目 | 作者 | 许可证 | 说明 |
|---|---|---|---|
| 《搞机工具箱》Web 版 6.3.9 | 晨钟酱（CzJam） | GPL-3.0 | 仅通过 `https://czjam.github.io/gjgjxweb/` 外链，未打包、未修改其代码；本应用不是其衍生作品 |

## 修改说明

- adb 二进制来自 Termux 的 `android-tools` 构建，包含 Termux 的 Android 适配补丁；本应用未再修改其源码。
- libusb 以静态方式链接进 adb。本项目未修改 libusb 源码，但所使用的 Termux 构建可能包含补丁，获取方式见 `third_party/libusb/README.md`。
- `AdbMdns`、`AdbPairingService` 参考了 Shizuku 的实现思路与交互方式；截至本清单更新时，未发现逐行复制。若后续确认存在代码复制，将在对应文件头与本清单补充 Apache-2.0 §4(b) 的修改声明。

## LGPL 合规说明（libusb）

libusb 采用 LGPL-2.1，以静态方式链接进 `libadb.so`。为满足「可替换该库并重新链接」的条件，本项目提供：

- 实际使用的 libusb 源码来源、版本与补丁清单：`third_party/libusb/README.md`
- adb 的构建参数与可复现构建脚本：`third_party/adb/build.sh`
- Termux `android-tools` 包版本与校验信息：`third_party/adb/README.md`
- LGPL-2.1 全文：`assets/licenses/LGPL-2.1.txt`

如需 libusb 源码副本、构建说明或其他形式的材料，可联系：ynhyttmy@qq.com

已知限制：本项目未保存 adb 的中间目标文件（`.o`），改用「可复现构建脚本 + 源码来源」的方式提供重新链接条件。该方式是否完全满足 LGPL-2.1 §6，建议在正式商用分发前咨询法律意见。

## 全文位置

- APK 内：`assets/licenses/`
- 源码仓库：`LICENSES/`
- 上游：各组件官方仓库的 LICENSE / NOTICE

Apache License 2.0：https://www.apache.org/licenses/LICENSE-2.0
GNU LGPL v2.1：https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html
GNU GPL v3.0：https://www.gnu.org/licenses/gpl-3.0.html
