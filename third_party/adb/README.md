# adb 二进制 — 来源与重建说明

`app/jniLibs/arm64-v8a/libadb.so` 与 `app/assets/adb-libs.zip`（109 个 `.so`）
来自 Termux 的 `android-tools` 包构建，版本与 `LocalAdb.LIBS_VERSION` 一致。

## 1. 版本

| 项 | 值 |
| --- | --- |
| 包名 | `android-tools` |
| 版本 | `37.0.0p1-3`（对应 `LocalAdb.LIBS_VERSION = "37.0.0p1-3"`） |
| 架构 | aarch64（arm64-v8a） |
| 来源 | https://github.com/termux/termux-packages/tree/master/packages/android-tools |
| 产物 | `libadb.so`（3,532,296 字节）+ `adb-libs.zip`（109 个文件，解压约 11 MB） |

## 2. 关键构建参数

```text
-DANDROID_TOOLS_USE_BUNDLED_LIBUSB=ON     # 静态链接 libusb（本项目当前状态）
```

> 改为动态链接（路线 B）：`build.sh` 会自动把它改成 `OFF` 并追加 `libusb` 依赖，
> 产物搬进项目后的收尾步骤见 `SWITCH-TO-DYNAMIC.md`。

其他依赖（Abseil、Protobuf、Brotli、fmt、LZ4、PCRE2、zstd、zlib、libc++）同样以
bundled 或 Termux 预编译包的方式进入 `adb-libs.zip`，清单见 `../../THIRD_PARTY_NOTICES.md`。

## 3. 获取原始包

```bash
# Termux 主仓库（版本目录按实际发布调整）
# https://packages.termux.dev/apt/termux-main/pool/main/a/android-tools/
curl -LO https://packages.termux.dev/apt/termux-main/pool/main/a/android-tools/android-tools_37.0.0p1-3_aarch64.deb
sha256sum android-tools_37.0.0p1-3_aarch64.deb

dpkg-deb -x android-tools_37.0.0p1-3_aarch64.deb extracted
# extracted/data/data/com.termux/files/usr/bin/adb
```

> 构建时使用的 `.deb` 校验值未随仓库保存；重新分发前建议重新下载并记录 SHA-256。

## 4. 重建步骤

见 `build.sh`。需要 Linux + Android NDK，Windows 上无法直接完成。

## 5. 已知限制

- 本仓库未保存 adb 的中间目标文件（`.o`）
- 重建脚本照 Termux 官方流程编写，**未在本项目环境实际跑通**；首次使用需按 Termux 的
  `packages/android-tools/build.sh` 校准参数
- adb 二进制包含 Termux 的 Android 适配补丁，本项目未再修改
