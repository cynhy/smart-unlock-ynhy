#!/usr/bin/env bash
# 重建 adb —— 动态链接 libusb 版（路线 B）
#
# 环境要求：Linux x86_64、git、docker（推荐）
# 产物：out/adb、out/libs/*.so（含 libusb-1.0.so）、out/adb-libs.zip
#
# 与静态版的区别只有两处（本脚本自动改）：
#   1. -DANDROID_TOOLS_USE_BUNDLED_LIBUSB=ON  →  OFF
#   2. TERMUX_PKG_DEPENDS 末尾追加 libusb
#
# 注意：本脚本照 Termux 官方构建流程编写，未在本项目环境实际跑通。
#       首次使用请对照 termux-packages/packages/android-tools/build.sh 校准。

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

BUILD_SH="$WORK/termux-packages/packages/android-tools/build.sh"
[ -f "$BUILD_SH" ] || { echo "找不到 $BUILD_SH" >&2; exit 2; }

echo "==> 2. 打补丁：改为动态链接 libusb"
if grep -q 'ANDROID_TOOLS_USE_BUNDLED_LIBUSB=ON' "$BUILD_SH"; then
  sed -i 's/ANDROID_TOOLS_USE_BUNDLED_LIBUSB=ON/ANDROID_TOOLS_USE_BUNDLED_LIBUSB=OFF/' "$BUILD_SH"
  echo "    已切换 bundled libusb → OFF"
else
  echo "    已是 OFF 或格式变化，请人工确认"
fi

# 依赖里追加 libusb（已存在则跳过）
if grep -q '^TERMUX_PKG_DEPENDS=' "$BUILD_SH" && ! grep -q 'TERMUX_PKG_DEPENDS=.*libusb' "$BUILD_SH"; then
  sed -i '/^TERMUX_PKG_DEPENDS=/ s/"$/ , libusb"/' "$BUILD_SH"
  # 修正多余空格
  sed -i 's/" , libusb"/", libusb"/' "$BUILD_SH"
  echo "    已在 TERMUX_PKG_DEPENDS 追加 libusb"
else
  echo "    TERMUX_PKG_DEPENDS 已含 libusb 或未找到该行"
fi

echo "    当前配置："
grep -E 'TERMUX_PKG_DEPENDS=|ANDROID_TOOLS_USE_BUNDLED_LIBUSB' "$BUILD_SH" | sed 's/^/      /'

echo "==> 3. 构建 android-tools（docker）"
if command -v docker >/dev/null 2>&1; then
  mkdir -p "$HOME/.termux-build"
  docker run --rm \
    -v "$WORK/termux-packages:/home/builder/termux-packages" \
    -v "$HOME/.termux-build:/home/builder/.termux-build" \
    -w /home/builder/termux-packages \
    termux/package-builder \
    ./build-package.sh -a "$ARCH" android-tools
else
  echo "未找到 docker。请在装有 Android NDK 的 Linux 上手动执行：" >&2
  echo "  cd $WORK/termux-packages && ./build-package.sh -a $ARCH android-tools" >&2
  exit 3
fi

echo "==> 4. 收集产物"
DEB=$(find "$WORK/termux-packages/output" -name "android-tools_*_${ARCH}.deb" | sort | tail -n 1)
if [ -z "$DEB" ]; then
  echo "未找到 .deb，检查构建是否成功" >&2
  exit 4
fi

rm -rf "$WORK/extract"
dpkg-deb -x "$DEB" "$WORK/extract"

PREFIX="$WORK/extract/data/data/com.termux/files/usr"
ADB_BIN="$PREFIX/bin/adb"
[ -f "$ADB_BIN" ] || { echo "解包后未找到 adb" >&2; exit 5; }

cp "$ADB_BIN" "$OUT/adb"
mkdir -p "$OUT/libs"
cp -a "$PREFIX/lib/." "$OUT/libs/" 2>/dev/null || true

echo "==> 5. 关键校验：必须动态依赖 libusb-1.0.so"
if command -v readelf >/dev/null 2>&1; then
  DEPS=$(readelf -d "$OUT/adb" | grep NEEDED || true)
  echo "$DEPS" | sed 's/^/    /'
  if echo "$DEPS" | grep -q 'libusb-1.0.so'; then
    echo "    ✓ 动态链接生效"
  else
    echo "    ✗ 未出现 libusb-1.0.so，补丁没生效，不要继续" >&2
    exit 6
  fi
else
  echo "    未安装 readelf，跳过校验（请手动确认）"
fi

echo "==> 6. 打包 adb-libs.zip（含 libusb-1.0.so）"
if [ -f "$OUT/libs/libusb-1.0.so" ]; then
  echo "    libusb-1.0.so 已在 libs 中"
else
  echo "    ⚠ libs 中没有 libusb-1.0.so，请从 libusb 包补齐后再打包" >&2
fi
( cd "$OUT/libs" && zip -q -r "$OUT/adb-libs.zip" . -i '*.so*' )

echo
echo "完成：$OUT/adb  $OUT/adb-libs.zip"
echo "替换到项目中："
echo "  cp $OUT/adb app/jniLibs/arm64-v8a/libadb.so"
echo "  cp $OUT/adb-libs.zip app/assets/adb-libs.zip"
echo "然后按 third_party/adb/SWITCH-TO-DYNAMIC.md 的清单收尾。"
