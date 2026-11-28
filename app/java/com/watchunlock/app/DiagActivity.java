package com.watchunlock.app;

import android.app.Activity;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import java.io.File;
import java.io.FileOutputStream;
import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.Locale;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

/**
 * 诊断包：把排查一个问题需要的信息一次性收齐。
 *
 * 没有这一页的时候，一个「解不开锁」的反馈要来回问好几轮：什么机型、什么 ROM、
 * --check 输出、日志尾部、配置、有没有重新部署过。这里一次打完包直接分享。
 *
 * 明确不导出：锁屏 PIN。配置文件里本来就没有 PIN（单独 600 文件），
 * --check 里的 pin_len 也在打包前脱敏成占位符。
 */
public class DiagActivity extends Activity {

    private static final int C_BG = 0xFFF3F4F6;
    private static final int C_CARD = 0xFFFFFFFF;
    private static final int C_PRIMARY = 0xFF2563EB;
    private static final int C_TEXT = 0xFF111827;
    private static final int C_SUB = 0xFF6B7280;

    private final Handler ui = new Handler(Looper.getMainLooper());
    private final ExecutorService pool = Executors.newSingleThreadExecutor();

    private TextView tvStatus;
    private TextView tvPreview;
    private Button btnGen;
    private String lastDiag = "";

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        I18n.init(this);
        Privilege.init(this);
        buildUi();
    }

    private int dp(int v) {
        return (int) (v * getResources().getDisplayMetrics().density + 0.5f);
    }

    private void buildUi() {
        ScrollView sv = new ScrollView(this);
        sv.setBackgroundColor(C_BG);
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(dp(16), dp(18), dp(16), dp(28));
        sv.addView(root, new LinearLayout.LayoutParams(-1, -2));

        TextView title = new TextView(this);
        title.setText(I18n.t("导出诊断包", "Export diagnostics"));
        title.setTextSize(22);
        title.setTextColor(C_TEXT);
        title.getPaint().setFakeBoldText(true);
        root.addView(title);

        TextView sub = new TextView(this);
        sub.setTextSize(12);
        sub.setTextColor(C_SUB);
        LinearLayout.LayoutParams lpSub = new LinearLayout.LayoutParams(-1, -2);
        lpSub.topMargin = dp(4);
        root.addView(sub, lpSub);
        sub.setText(I18n.t(
                "打包内容：机型与系统版本、自检输出（--check）、守护状态、当前配置、日志尾部 500 行、"
                        + "应用侧开关与脚本指纹。\n\n"
                        + "不会包含：锁屏 PIN（配置里本来就没有，自检里的长度也做了脱敏）。\n\n"
                        + "生成的 zip 在应用缓存目录，点「分享」可以直接发给自己或粘贴到反馈里。",
                "Contains: device and OS version, the self-check output (--check), daemon state, current "
                        + "configuration, the last 500 log lines, in-app switches and script fingerprints.\n\n"
                        + "Not included: your lock-screen PIN (never in the config; the length shown by the "
                        + "self-check is redacted here).\n\n"
                        + "The zip is written to the app cache; tap Share to send it to yourself or attach it "
                        + "to a report."));

        LinearLayout card = new LinearLayout(this);
        card.setOrientation(LinearLayout.VERTICAL);
        GradientDrawable g = new GradientDrawable();
        g.setColor(C_CARD);
        g.setCornerRadius(dp(16));
        card.setBackground(g);
        card.setPadding(dp(16), dp(14), dp(16), dp(14));
        card.setElevation(dp(1));

        btnGen = new Button(this);
        btnGen.setText(I18n.t("生成并分享", "Generate & share"));
        btnGen.setAllCaps(false);
        btnGen.setTextSize(14);
        btnGen.setTextColor(0xFFFFFFFF);
        btnGen.setBackgroundTintList(android.content.res.ColorStateList.valueOf(C_PRIMARY));
        btnGen.setOnClickListener(v -> generate());
        card.addView(btnGen, new LinearLayout.LayoutParams(-1, dp(46)));

        Button copy = new Button(this);
        copy.setText(I18n.t("只复制为文本（备用）", "Copy as text instead"));
        copy.setAllCaps(false);
        copy.setTextSize(13);
        copy.setTextColor(C_PRIMARY);
        copy.setBackground(null);
        copy.setOnClickListener(v -> copyText());
        LinearLayout.LayoutParams lpCopy = new LinearLayout.LayoutParams(-1, -2);
        lpCopy.topMargin = dp(4);
        card.addView(copy, lpCopy);

        tvStatus = new TextView(this);
        tvStatus.setTextSize(12);
        tvStatus.setTextColor(C_SUB);
        tvStatus.setText(I18n.t("还没有生成。", "Nothing generated yet."));
        LinearLayout.LayoutParams lpSt = new LinearLayout.LayoutParams(-1, -2);
        lpSt.topMargin = dp(8);
        card.addView(tvStatus, lpSt);

        LinearLayout.LayoutParams lpCard = new LinearLayout.LayoutParams(-1, -2);
        lpCard.topMargin = dp(14);
        root.addView(card, lpCard);

        tvPreview = new TextView(this);
        tvPreview.setTextSize(11);
        tvPreview.setTextColor(C_SUB);
        tvPreview.setTypeface(android.graphics.Typeface.MONOSPACE);
        tvPreview.setTextIsSelectable(true);
        LinearLayout.LayoutParams lpPrev = new LinearLayout.LayoutParams(-1, -2);
        lpPrev.topMargin = dp(14);
        root.addView(tvPreview, lpPrev);

        setContentView(sv);
    }

    // ---------------------------------------------------------------- 生成

    private void generate() {
        btnGen.setEnabled(false);
        tvStatus.setText(I18n.t("正在收集（自检最长约 90 秒）…",
                "Collecting (the self-check can take up to ~90 s)…"));
        pool.execute(() -> {
            String diag = collect();
            String app = appInfo();
            lastDiag = redact(diag) + "\n===== app =====\n" + app;
            File zip = buildZip(lastDiag);
            final File f = zip;
            ui.post(() -> {
                btnGen.setEnabled(true);
                if (f == null) {
                    tvStatus.setTextColor(0xFFDC2626);
                    tvStatus.setText(I18n.t("生成失败：可先用下面的「只复制为文本」把内容复制出来。",
                            "Failed to build the zip. Use “Copy as text” below instead."));
                    return;
                }
                tvStatus.setTextColor(C_SUB);
                tvStatus.setText(I18n.t("已生成：%s\n大小 %d KB",
                        "Created: %s\n%d KB", f.getName(), f.length() / 1024));
                tvPreview.setText(tail(lastDiag, 1200));
                share(f);
            });
        });
    }

    /** 一次 shell 调用把需要的都取回来，避免十几次 Shizuku 往返 */
    private String collect() {
        if (!Privilege.ensureReady()) {
            return "===== device =====\n" + I18n.t("授权不可用：", "Privilege unavailable: ")
                    + Privilege.modeLabel() + " / " + Privilege.statusText() + "\n";
        }
        String cmd = "echo '===== device ====='; "
                + "getprop ro.product.brand; getprop ro.product.model; "
                + "getprop ro.build.version.release; getprop ro.build.version.sdk; "
                + "getprop ro.mi.os.version.name; getprop ro.build.display.id; "
                + "echo '===== check ====='; sh " + Scripts.DAEMON + " --check 2>&1; "
                + "echo '===== state ====='; cat " + Scripts.STATE + " 2>&1; "
                + "echo '===== config ====='; cat " + Scripts.CONF + " 2>&1; "
                + "echo '===== options ====='; cat " + Scripts.OPTS + " 2>&1; "
                + "echo '===== extend ====='; "
                + "echo -n 'extended_file='; [ -f /data/local/tmp/wu.extended ] && echo yes || echo no; "
                + "echo -n 'extpin='; [ -s " + Scripts.EXT_PIN + " ] && echo present || echo missing; "
                + "echo '===== log ====='; tail -n 500 " + Scripts.LOG + " 2>&1; "
                + "echo '===== end ====='";
        try {
            return Privilege.run(cmd, 120000).text();
        } catch (Throwable t) {
            return "collect failed: " + t.getClass().getSimpleName();
        }
    }

    /** 应用侧信息：这一块最常用来判断「是不是升级后忘了重新部署」 */
    private String appInfo() {
        StringBuilder sb = new StringBuilder();
        try {
            android.content.pm.PackageInfo pi =
                    getPackageManager().getPackageInfo(getPackageName(), 0);
            sb.append("versionName=").append(pi.versionName).append('\n');
            sb.append("versionCode=").append(pi.versionCode).append('\n');
        } catch (Throwable ignored) {
        }
        sb.append("abi=").append(android.os.Build.SUPPORTED_ABIS.length > 0
                ? android.os.Build.SUPPORTED_ABIS[0] : "?").append('\n');
        sb.append("privilege_mode=").append(Prefs.privilegeMode(this)).append('\n');
        sb.append("privilege_status=").append(Privilege.statusText()).append('\n');
        sb.append("want_running=").append(Prefs.wantRunning(this)).append('\n');
        sb.append("trigger_mode=").append(Prefs.triggerMode(this)).append('\n');
        sb.append("screen_off_on_leave=").append(Prefs.screenOffOnLeave(this)).append('\n');
        sb.append("extend_unlock=").append(Prefs.extendUnlock(this)).append('\n');
        sb.append("a17_compat=").append(Prefs.a17Compat(this)).append('\n');
        sb.append("tile_enabled=").append(Prefs.tileEnabled(this)).append('\n');
        sb.append("presence_live=").append(Prefs.presenceLive(this)).append('\n');
        sb.append("asset_fingerprint=").append(Scripts.assetFingerprint(this)).append('\n');
        sb.append("deployed_fingerprint=").append(Scripts.deployedFingerprint()).append('\n');
        sb.append("script_stale=").append(Scripts.scriptStale(this)).append('\n');
        return sb.toString();
    }

    /** pin_len 这类「能反推 PIN 长度」的字段一律抹掉再打包 */
    private String redact(String s) {
        if (s == null) return "";
        String out = s.replaceAll("(?m)^(pin_len\\s*:\\s*)\\d+", "$1<redacted>");
        out = out.replaceAll("(?m)^(PIN_TEXT\\s*=).*$", "$1<redacted>");
        return out;
    }

    private File buildZip(String body) {
        try {
            File dir = DiagProvider.dir(this);
            String stamp = new SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(new Date());
            File out = new File(dir, "wu-diag-" + stamp + ".zip");
            ZipOutputStream z = new ZipOutputStream(new FileOutputStream(out));
            put(z, "README.txt", readme());
            put(z, "app.txt", appInfo());
            put(z, "diag.txt", body);
            z.close();
            return out;
        } catch (Throwable t) {
            return null;
        }
    }

    private void put(ZipOutputStream z, String name, String content) {
        try {
            z.putNextEntry(new ZipEntry(name));
            z.write(content == null ? new byte[0] : content.getBytes("UTF-8"));
            z.closeEntry();
        } catch (Throwable ignored) {
        }
    }

    private String readme() {
        return I18n.t(
                "Smart Unlock 诊断包\n\n"
                        + "app.txt   应用侧：版本号、授权方式、各开关状态、脚本指纹\n"
                        + "diag.txt  设备侧：机型 / 系统版本 / --check 自检 / 守护状态 / 配置 / 日志尾部 500 行\n\n"
                        + "看什么：\n"
                        + "- 解不开锁：先看 diag.txt 的 check 段（watch_online / locked / status / reason）\n"
                        + "- 升级后行为没变：看 app.txt 的 script_stale，true 表示手机里跑的还是旧脚本，"
                        + "需要在应用里重新「部署并启用」\n"
                        + "- 上滑解不开锁：看 check 段的 touch_dev / touch_btn / swipe_div。"
                        + "touch_btn=no 表示触摸屏不上报按下/抬起，守护会退回「碰一下」，"
                        + "swipe_div 越小越容易触发（阈值 = 屏高 / swipe_div）\n\n"
                        + "本包不含锁屏 PIN。",
                "Smart Unlock diagnostics\n\n"
                        + "app.txt   app side: version, privilege engine, switch states, script fingerprints\n"
                        + "diag.txt  device side: model / OS build / --check output / daemon state / config / "
                        + "last 500 log lines\n\n"
                        + "What to look at:\n"
                        + "- Cannot unlock: check the check block in diag.txt (watch_online / locked / status / "
                        + "reason)\n"
                        + "- Behaviour unchanged after an upgrade: look at script_stale in app.txt — true means "
                        + "the phone still runs the old script, so deploy again in the app\n"
                        + "- Swipe-to-unlock does not fire: look at touch_dev / touch_btn / swipe_div in the "
                        + "check block. touch_btn=no means the touch screen does not report press/release, so "
                        + "the daemon falls back to tap; a smaller swipe_div makes triggering easier "
                        + "(threshold = screen height / swipe_div)\n\n"
                        + "This bundle never contains your PIN.");
    }

    private void share(File f) {
        try {
            Uri u = DiagProvider.uriFor(this, f);
            Intent i = new Intent(Intent.ACTION_SEND);
            i.setType("application/zip");
            i.putExtra(Intent.EXTRA_STREAM, u);
            i.putExtra(Intent.EXTRA_SUBJECT, "Smart Unlock diagnostics");
            i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
            startActivity(Intent.createChooser(i, I18n.t("分享诊断包", "Share diagnostics")));
        } catch (Throwable t) {
            tvStatus.setText(I18n.t("分享失败（%s）。文件仍在：%s",
                    "Share failed (%s). The file is still at: %s",
                    t.getClass().getSimpleName(), f.getAbsolutePath()));
        }
    }

    private void copyText() {
        try {
            String s = lastDiag.isEmpty() ? I18n.t("请先点「生成并分享」。",
                    "Generate the bundle first.") : lastDiag;
            ClipboardManager cm = (ClipboardManager) getSystemService(Context.CLIPBOARD_SERVICE);
            cm.setPrimaryClip(ClipData.newPlainText("wu-diag", s));
            Toast.makeText(this, I18n.t("已复制", "Copied"), Toast.LENGTH_SHORT).show();
            if (!lastDiag.isEmpty()) tvPreview.setText(tail(lastDiag, 1200));
        } catch (Throwable t) {
            Toast.makeText(this, I18n.t("复制失败", "Copy failed"), Toast.LENGTH_SHORT).show();
        }
    }

    /** 只显示尾巴，避免一屏塞几万字 */
    private String tail(String s, int max) {
        if (s == null) return "";
        return s.length() <= max ? s : "…\n" + s.substring(s.length() - max);
    }

    @Override
    protected void onDestroy() {
        pool.shutdownNow();
        super.onDestroy();
    }
}
