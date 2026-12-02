# libusb（LGPL-2.1）— 来源与重链接说明

本目录用于满足 LGPL-2.1 对「可替换该库并重新链接」的要求。
libusb 没有以独立 `.so` 形式分发，而是被 **静态链接** 进 `app/jniLibs/arm64-v8a/libadb.so`。

## 1. 来源

- 上游项目：https://github.com/libusb/libusb
- 本项目实际使用的副本：Termux `android-tools` 包构建时 bundled 的 libusb
  （构建参数 `-DANDROID_TOOLS_USE_BUNDLED_LIBUSB=ON`，见 `../adb/README.md`）
- 引入路径：AOSP adb 源码树的 `third_party/libusb` 子模块，由 Termux 构建脚本拉取

本项目**未修改** libusb 源码。Termux 的构建可能带有 Android 适配补丁，
补丁内容以 Termux 对应版本的 `android-tools` 构建脚本为准。

## 2. 获取源码

```bash
# 1) Termux 的 android-tools 构建脚本（含 bundled libusb 的拉取与补丁步骤）
git clone https://github.com/termux/termux-packages
sed -n '1,200p' termux-packages/packages/android-tools/build.sh

# 2) libusb 上游源码（版本以 adb 的 third_party/libusb 子模块指向的 tag 为准）
git clone https://github.com/libusb/libusb
```

若需要本项目构建时实际使用的源码副本，可来信索取：ynhyttmy@qq.com

## 3. 重新链接

1. 按 `../adb/build.sh` 准备 Linux + Android NDK 构建环境
2. 替换 libusb 源码（或先打上自己的修改）
3. 用 `-DANDROID_TOOLS_USE_BUNDLED_LIBUSB=ON` 重新构建 adb
4. 用产物替换 `app/jniLibs/arm64-v8a/libadb.so`
5. 校验：

```bash
readelf -d libadb.so | grep NEEDED     # 静态链接时不会出现 libusb-1.0.so
strings libadb.so | grep libusb_init   # 应能看到符号，确认已链入
```

## 4. 已知限制

- 本项目未保存 adb 的中间目标文件（`.o`），改用「源码 + 可复现构建脚本」提供重链接条件
- 该方式是否完全满足 LGPL-2.1 §6，建议在正式商用分发前咨询法律意见
- 若改为动态链接（让用户可直接替换 `libusb-1.0.so`），可彻底消除这一不确定性，改动见
  `../../6.5.3-开发记录-2026-11-29.md` 上游的整改清单说明
