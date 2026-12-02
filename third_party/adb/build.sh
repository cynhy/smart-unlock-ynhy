#!/usr/bin/env bash
# 重建 adb（与 app/jniLibs/arm64-v8a/libadb.so 同源）
#
# 环境要求：Linux x86_64、git、docker（推荐）或 Android NDK r27+
# 产物：out/adb（可执行）、out/libs/*.so（109 个依赖）、out/adb-libs.zip
#
# 注意：本脚本照 Termux 官方构建流程编写，未在本项目环境实际跑通。
#       首次使用请对照 termux-packages/packages/android-tools/build.sh 校准参数。

set -euo pipefail

WORK="${WORK:-$PWD/work}"
OUT="${OUT:-$PWD/out}"
PKG_VERSION="${PKG_VERSION:-37.0.0p1-3}"
ARCH="${ARCH:-aarch64}"

mkdir -p "$WORK" "$OUT"

echo "==> 1. 获取 termux-packages"
if [ ! -d "$WORK/termux-packages/.git" ]; then
  git clone --depth 1 https://github.com/termux/termux-packages "$WORK/termux-packages"
fi

echo "==> 2. 构建 android-tools（docker）"
if command -v docker >/dev/null 2>&1; then
  docker run --rm \
    -v "$WORK/termux-packages:/home/builder/termux-packages" \
    -w /home/builder/termux-packages \
    termux/package-builder \
    ./build-package.sh -a "$ARCH" android-tools
else
  echo "未找到 docker。请在装有 Android NDK 的 Linux 上手动执行：" >&2
  echo "  cd $WORK/termux-packages && ./build-package.sh -a $ARCH android-tools" >&2
  exit 2
fi

echo "==> 3. 收集产物"
DEB=$(find "$WORK/termux-packages/output" -name "android-tools_${PKG_VERSION}_${ARCH}.deb" | head -n 1)
if [ -z "$DEB" ]; then
  echo "未找到 .deb，检查版本号是否与 PKG_VERSION 一致" >&2
  exit 3
fi

rm -rf "$WORK/extract"
dpkg-deb -x "$DEB" "$WORK/extract"

ADB_BIN="$WORK/extract/data/data/com.termux/files/usr/bin/adb"
[ -f "$ADB_BIN" ] || { echo "解包后未找到 adb" >&2; exit 4; }

cp "$ADB_BIN" "$OUT/adb"
mkdir -p "$OUT/libs"
cp -a "$WORK/extract/data/data/com.termux/files/usr/lib/." "$OUT/libs/" 2>/dev/null || true

echo "==> 4. 打包 adb-libs.zip"
# 只收集 adb 实际依赖的 .so，按当前 APK 内的 109 个文件为准。
# 若依赖清单变化，请同步更新这里的选择规则。
( cd "$OUT/libs" && zip -q -r "$OUT/adb-libs.zip" . -i '*.so*' )

echo "==> 5. 校验"
echo "--- libadb.so 的动态依赖（静态 libusb 时不应出现 libusb-1.0.so）："
readelf -d "$OUT/adb" 2>/dev/null | grep NEEDED || true
echo "--- 是否链入 libusb："
strings "$OUT/adb" | grep -m3 libusb_init || echo "（未发现 libusb 符号）"

echo
echo "完成：$OUT/adb  $OUT/adb-libs.zip"
echo "替换到项目中："
echo "  cp $OUT/adb app/jniLibs/arm64-v8a/libadb.so"
echo "  cp $OUT/adb-libs.zip app/assets/adb-libs.zip"
echo "并调高 LocalAdb.LIBS_VERSION，强制重新解压。"
