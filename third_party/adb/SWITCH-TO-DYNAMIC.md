# 切换到动态链接 libusb（路线 B）— 收尾清单

构建脚本已改成动态链接模式（`build.sh` 会自动把
`ANDROID_TOOLS_USE_BUNDLED_LIBUSB=ON` 改成 `OFF`，并把 `libusb` 加入依赖）。

本文是把**编译产物搬进项目**之后的收尾步骤。产物没到位之前，项目保持静态链接，
`THIRD_PARTY_NOTICES.md` 也必须继续写“静态链接”，不要提前改声明。

## 0. 产物检查

```bash
readelf -d out/adb | grep NEEDED        # 必须出现 libusb-1.0.so
ls -l out/libs/libusb-1.0.so            # 必须存在
```

两条都满足才继续。否则是补丁没生效，回到 `build.sh` 排查。

## 1. 替换二进制（3 处）

```bash
cp out/adb            app/jniLibs/arm64-v8a/libadb.so
cp out/adb-libs.zip   app/assets/adb-libs.zip
```

第三处在 `app/java/com/watchunlock/app/LocalAdb.java`：

```java
private static final String LIBS_VERSION = "37.0.0p1-3";
```

改成：

```java
private static final String LIBS_VERSION = "37.0.0p1-3-libusb1";
```

改版本号是为了让已安装用户重新解压 `adb-libs.zip`，否则手机会继续用旧的解压目录。

同时确认 `AndroidManifest.xml` 里 `android:extractNativeLibs="true"` 仍然是开启的。

**注意**：`libusb-1.0.so` 必须放在 `adb-libs.zip` 里，不要放 `jniLibs`。
`LocalAdb` 把 zip 解压到 `filesDir/adb/lib` 并设为 `LD_LIBRARY_PATH`，
放 `jniLibs` 会落到 `nativeLibraryDir`，不在搜索路径里，运行时会找不到。

## 2. 功能回归（必须全过）

| 项 | 命令 / 操作 | 期望 |
| --- | --- | --- |
| 启动服务 | 授权页点连接 | 成功，无 “library not found” |
| 配对 | 无线调试输入配对码 | 成功 |
| 连接 | 自动连接 | 成功 |
| 执行命令 | 部署并启用 | 成功写入脚本 |
| 推送文件 | 同上 | 成功 |

任一项失败，先看日志里有没有 `libusb` 或 `cannot link` 字样。
失败就回退（见第 5 节），别急着发版。

## 3. 许可证声明同步（产物替换后立刻做）

### 3.1 `THIRD_PARTY_NOTICES.md`

libusb 那行的描述改掉：

```text
| libusb | 随 APK 分发 libusb-1.0.so（动态链接）；来源见 third_party/libusb/ | LGPL-2.1 | libusb developers | LGPL-2.1.txt、NOTICE-libusb.txt |
```

「LGPL 合规说明」整段重写为动态链接版本：

- 不再需要源码副本与重链接材料作为强制义务
- 但要写明：`libusb-1.0.so` 随 APK 分发，用户可直接替换该文件
- 保留源码链接（Termux libusb 包）作为对应源码的获取方式

### 3.2 `app/assets/licenses/NOTICE-libusb.txt`

把「statically links libusb into libadb.so」改成
「ships libusb-1.0.so as a separate shared library; users may replace it」。

### 3.3 应用内文案

`AnnounceActivity.showLicenses()` 里 libusb 那条：

```text
· libusb（LGPL-2.1）——静态链接进 adb；源码与重链接材料见 third_party/
```

改成：

```text
· libusb（LGPL-2.1）——以 libusb-1.0.so 随应用分发，可直接替换
```

### 3.4 README

`README.md` / `README.en.md` 的「许可证」段里，把
「libusb 为 LGPL-2.1，以静态方式链接」改成「以独立 .so 分发，可替换」。

## 4. 验收

```bash
# 1. 动态依赖确实存在
readelf -d app/jniLibs/arm64-v8a/libadb.so | grep NEEDED

# 2. APK 里确实带了 libusb
unzip -l app/build/*.apk | grep -i libusb

# 3. 许可证检查
pwsh -File scripts/verify-licenses.ps1
```

第二条是最容易漏的：`adb-libs.zip` 是 assets 里的一个 zip，要确认
`libusb-1.0.so` 真的被打进去了。

## 5. 回退

产物或回归出问题时，回到静态链接：

```bash
git checkout HEAD~1 -- app/jniLibs/arm64-v8a/libadb.so app/assets/adb-libs.zip
# 把 LocalAdb.LIBS_VERSION 改回 "37.0.0p1-3"
# 把 THIRD_PARTY_NOTICES.md 的 libusb 描述改回静态
```

因为 `LIBS_VERSION` 变了会触发重新解压，回退时务必一并改回，
否则手机会解压出新旧混合的目录。

## 6. 为什么值得做

| | 静态（现状） | 动态（路线 B） |
| --- | --- | --- |
| LGPL 义务 | 要持续提供源码、构建脚本、重链接方式 | 只需让用户能替换 `.so` |
| 维护成本 | 每次发版都要同步源码包 | 一次性 |
| 风险 | 无（已经在跑） | 加载失败会导致无线调试整体不可用 |
| 体积 | 略小 | 多约 100 KB |
