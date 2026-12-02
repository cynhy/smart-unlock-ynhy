param(
    [string]$RepoRoot = ".",
    [string]$Apk = ""
)

$ErrorActionPreference = 'Stop'
$script:fail = 0

function Ok($m)   { Write-Host "OK   $m" }
function Bad($m)  { Write-Host "FAIL $m"; $script:fail++ }
function Warn($m) { Write-Host "WARN $m" }

Set-Location $RepoRoot

$files = @(
    "LICENSE",
    "THIRD_PARTY_NOTICES.md",
    "app/assets/licenses/LICENSE-BSD-3-Clause.txt",
    "app/assets/licenses/MIT-Shizuku-API.txt",
    "app/assets/licenses/Apache-2.0.txt",
    "app/assets/licenses/NOTICE-adb.txt",
    "app/assets/licenses/LGPL-2.1.txt",
    "app/assets/licenses/NOTICE-libusb.txt",
    "app/assets/licenses/BSD-3-Clause-Protobuf.txt",
    "app/assets/licenses/MIT-Brotli.txt",
    "app/assets/licenses/MIT-fmt.txt",
    "app/assets/licenses/BSD-2-Clause-LZ4.txt",
    "app/assets/licenses/BSD-3-Clause-PCRE2.txt",
    "app/assets/licenses/BSD-3-Clause-zstd.txt",
    "app/assets/licenses/Zlib.txt",
    "app/assets/licenses/Apache-2.0-LLVM-exception-libc++.txt",
    "app/assets/licenses/BSD-3-Clause-BoringSSL-Go.txt",
    "app/assets/licenses/THIRD_PARTY_NOTICES.md"
)

Write-Host "== 仓库文件 =="
foreach ($f in $files) {
    if (Test-Path -LiteralPath $f) { Ok $f } else { Bad "缺少 $f" }
}

Write-Host ""
Write-Host "== 文案检查 =="
$docHits = Select-String -Path "README.md","README.en.md","docs\*.md" -Pattern "仅供学习" -ErrorAction SilentlyContinue
if ($docHits) { Bad "README/docs 仍有与 BSD-3 冲突的使用限制" } else { Ok "无“仅供学习”限制" }

$shizukuHits = Select-String -Path "THIRD_PARTY_NOTICES.md","README.md" `
    -Pattern 'Shizuku[ -]?API[^。\r\n]*Apache-2\.0' -ErrorAction SilentlyContinue
if ($shizukuHits) { Bad "Shizuku-API 仍被标为 Apache-2.0（应为 MIT）" } else { Ok "Shizuku-API 未被误标" }

$libHits = Select-String -Path "THIRD_PARTY_NOTICES.md" `
    -Pattern '(Protobuf|Brotli|fmt|LZ4|PCRE2|zstd|zlib)[^。\r\n]*Apache-2\.0' -ErrorAction SilentlyContinue
if ($libHits) { Warn "请核对上面这些库的许可证，它们多数不是 Apache-2.0" } else { Ok "未发现把常见 BSD/MIT 库统称 Apache-2.0" }

Write-Host ""
Write-Host "== libadb / libusb =="
$adb = "app/jniLibs/arm64-v8a/libadb.so"
if (Test-Path -LiteralPath $adb) {
    $bytes = [System.IO.File]::ReadAllBytes((Resolve-Path $adb))
    $text = [System.Text.Encoding]::ASCII.GetString($bytes)
    if ($text.Contains("libusb_init_context")) {
        if ($text.Contains("libusb-1.0.so")) {
            Ok "libusb 可能为动态链接（二进制内含 libusb-1.0.so 字符串）"
        } else {
            Warn "libusb 为静态链接：确认 LGPL 源码/重链接材料，或改走路线 A/B"
        }
    } else {
        Warn "libadb.so 中未发现 libusb 符号，确认是否已改走纯 Java ADB"
    }
} else {
    Warn "未找到 $adb（路线 A 下正常）"
}

Write-Host ""
Write-Host "== APK =="
if (-not $Apk) {
    $candidate = Get-ChildItem "app\build\*.apk" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($candidate) { $Apk = $candidate.FullName }
}

if ($Apk -and (Test-Path -LiteralPath $Apk)) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [System.IO.Compression.ZipFile]::OpenRead((Resolve-Path $Apk))
    try {
        $names = $zip.Entries | ForEach-Object { $_.FullName }

        foreach ($f in $files) {
            if ($f -like "app/assets/licenses/*") {
                $rel = $f.Substring("app/assets/licenses/".Length)
                if ($names -contains "assets/licenses/$rel") {
                    Ok "APK: assets/licenses/$rel"
                } else {
                    Bad "APK 缺少 assets/licenses/$rel"
                }
            }
        }

        $webHits = $names | Where-Object { $_ -match '^assets/.*(gjgjx|\.html?$|\.js$)' }
        if ($webHits) { Bad "APK 内出现网页文件，确认是否误打包 GPL 页面" } else { Ok "APK 内未打包 GPL 网页" }
    }
    finally {
        $zip.Dispose()
    }
} else {
    Warn "未找到 APK（只做仓库检查）"
}

Write-Host ""
if ($script:fail -eq 0) {
    Write-Host "结果: PASS"
    exit 0
} else {
    Write-Host "结果: $($script:fail) 项 FAIL"
    exit 1
}
