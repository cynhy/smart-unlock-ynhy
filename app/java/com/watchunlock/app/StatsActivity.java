package com.watchunlock.app;

import android.app.Activity;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.RectF;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.view.Gravity;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * 解锁统计：把 wu.log 里散落的 result / timing / trigger 行汇总成一眼能看懂的几张表。
 *
 * 为什么要有这一页：交接一个「看不见的功能」最怕对方无法判断它还健康不健康。
 * 原始日志 300 行只能靠自己 grep，这一页直接回答「今天解了几次、成不成、慢不慢、为什么没解」。
 *
 * 全部在本地解析，不联网、不上报。
 */
public class StatsActivity extends Activity {

    private static final int C_BG = 0xFFF3F4F6;
    private static final int C_CARD = 0xFFFFFFFF;
    private static final int C_PRIMARY = 0xFF2563EB;
    private static final int C_TEXT = 0xFF111827;
    private static final int C_SUB = 0xFF6B7280;
    private static final int C_LINE = 0xFFE5E7EB;
    private static final int C_OK = 0xFF16A34A;
    private static final int C_DANGER = 0xFFDC2626;

    /** 日志行：11-28 22:49:04 result: unlocked (total=620ms) */
    private static final Pattern P_LINE = Pattern.compile("^(\\d{2}-\\d{2}) (\\d{2}:\\d{2}:\\d{2}) (.*)$");
    private static final Pattern P_TOTAL = Pattern.compile("total=(\\d+)ms");
    private static final Pattern P_TIMING =
            Pattern.compile("timing: lock=(\\d+)ms presence=(\\d+)ms inject=(\\d+)ms");

    private final Handler ui = new Handler(Looper.getMainLooper());
    private final ExecutorService pool = Executors.newSingleThreadExecutor();

    private TextView tvSummary;
    private TextView tvEmpty;
    private BarChart chart;
    private LinearLayout detailBox;
    private TextView tvLastOk;

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        I18n.init(this);
        buildUi();
        load();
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

        LinearLayout titleRow = new LinearLayout(this);
        titleRow.setOrientation(LinearLayout.HORIZONTAL);
        titleRow.setGravity(Gravity.CENTER_VERTICAL);
        TextView title = new TextView(this);
        title.setText(I18n.t("解锁统计", "Unlock stats"));
        title.setTextSize(22);
        title.setTextColor(C_TEXT);
        title.getPaint().setFakeBoldText(true);
        titleRow.addView(title, new LinearLayout.LayoutParams(0, -2, 1));
        Button refresh = textButton(I18n.t("刷新", "Refresh"));
        refresh.setOnClickListener(v -> load());
        titleRow.addView(refresh);
        root.addView(titleRow);

        TextView sub = new TextView(this);
        sub.setText(I18n.t("数据来自手机上的 wu.log（含轮转的旧文件），只在本机解析，不会上传。",
                "Read from wu.log on the phone (including the rotated file). Parsed locally; nothing "
                        + "is uploaded."));
        sub.setTextSize(12);
        sub.setTextColor(C_SUB);
        LinearLayout.LayoutParams lpSub = new LinearLayout.LayoutParams(-1, -2);
        lpSub.topMargin = dp(4);
        root.addView(sub, lpSub);

        // 概要卡
        LinearLayout sumCard = card();
        tvSummary = new TextView(this);
        tvSummary.setTextSize(13);
        tvSummary.setTextColor(C_TEXT);
        tvSummary.setText(I18n.t("正在读取日志…", "Reading the log…"));
        sumCard.addView(tvSummary);
        tvLastOk = new TextView(this);
        tvLastOk.setTextSize(11);
        tvLastOk.setTextColor(C_SUB);
        LinearLayout.LayoutParams lpLast = new LinearLayout.LayoutParams(-1, -2);
        lpLast.topMargin = dp(6);
        sumCard.addView(tvLastOk, lpLast);
        addTo(root, sumCard, dp(12));

        // 柱状图卡
        LinearLayout chartCard = card();
        TextView chartTitle = sectionTitle(I18n.t("最近 7 天解锁次数", "Unlocks in the last 7 days"));
        chartCard.addView(chartTitle);
        chart = new BarChart(this);
        LinearLayout.LayoutParams lpChart = new LinearLayout.LayoutParams(-1, dp(170));
        lpChart.topMargin = dp(10);
        chartCard.addView(chart, lpChart);
        addTo(root, chartCard, dp(12));

        // 明细卡
        LinearLayout detailCard = card();
        detailCard.addView(sectionTitle(I18n.t("明细", "Details")));
        detailBox = new LinearLayout(this);
        detailBox.setOrientation(LinearLayout.VERTICAL);
        LinearLayout.LayoutParams lpBox = new LinearLayout.LayoutParams(-1, -2);
        lpBox.topMargin = dp(8);
        detailCard.addView(detailBox, lpBox);
        addTo(root, detailCard, dp(12));

        tvEmpty = new TextView(this);
        tvEmpty.setTextSize(13);
        tvEmpty.setTextColor(C_SUB);
        tvEmpty.setGravity(Gravity.CENTER);
        tvEmpty.setText(I18n.t("还没有可用日志：先部署并把「部署并启用」跑一次，"
                        + "之后每次亮屏解锁都会留下记录。",
                "No usable log yet. Deploy first; every screen-wake unlock leaves a record here."));
        tvEmpty.setVisibility(View.GONE);
        LinearLayout.LayoutParams lpEmpty = new LinearLayout.LayoutParams(-1, -2);
        lpEmpty.topMargin = dp(20);
        root.addView(tvEmpty, lpEmpty);

        setContentView(sv);
    }

    // ---------------------------------------------------------------- 读取/解析

    private void load() {
        tvSummary.setText(I18n.t("正在读取日志…", "Reading the log…"));
        pool.execute(() -> {
            String raw = "";
            try {
                raw = Scripts.logAll();
            } catch (Throwable ignored) {
            }
            final Stats st = parse(raw);
            final String rawFinal = raw;
            ui.post(() -> render(st, rawFinal));
        });
    }

    private static class Stats {
        int ok = 0;
        int fail = 0;
        int skip = 0;
        final List<Integer> totals = new ArrayList<>();
        final Map<String, Integer> days = new LinkedHashMap<>();
        final Map<String, Integer> triggers = new LinkedHashMap<>();
        final Map<String, Integer> skips = new LinkedHashMap<>();
        String lastOkTime = "";
        int leaves = 0;
    }

    private Stats parse(String raw) {
        Stats st = new Stats();
        if (raw == null || raw.trim().isEmpty()) return st;

        for (String line : raw.split("\n")) {
            Matcher m = P_LINE.matcher(line);
            String day;
            String clock;
            String body;
            if (m.matches()) {
                day = m.group(1);
                clock = m.group(2);
                body = m.group(3);
            } else {
                // 旧格式（没有前缀）也尽量认，日期按未知处理
                day = "";
                clock = "";
                body = line;
            }

            if (body.startsWith("result: unlocked")) {
                st.ok++;
                if (!day.isEmpty()) bump(st.days, day);
                st.lastOkTime = (day + " " + clock).trim();
                Matcher tm = P_TOTAL.matcher(body);
                if (tm.find()) {
                    st.totals.add(parseInt(tm.group(1)));
                }
            } else if (body.startsWith("timing: lock=")) {
                // 没有 total= 的旧日志用分段之和兜底（只补最后一次，避免重复计数）
                Matcher tm = P_TIMING.matcher(body);
                if (tm.find() && st.totals.isEmpty()) {
                    st.totals.add(parseInt(tm.group(1)) + parseInt(tm.group(2))
                            + parseInt(tm.group(3)));
                }
            } else if (body.startsWith("result: still locked")) {
                // 「应用重试」是中间态，最终由下一次尝试接手，不算失败
                if (!body.contains("app retry")) st.fail++;
            } else if (body.startsWith("trigger: ")) {
                String t = body.substring(9).trim();
                if (t.startsWith("连上可信 WiFi")) t = "wifi";
                bump(st.triggers, t);
            } else if (body.startsWith("skip: ") || body.startsWith("abort: ")) {
                st.skip++;
                bump(st.skips, reasonOf(body));
            } else if (body.contains("连续 3 次判定离线，恢复锁屏密码")) {
                st.leaves++;
            }
        }
        return st;
    }

    /** 把 skip/abort 行压成一个短原因，便于排行 */
    private String reasonOf(String body) {
        int i = body.indexOf(':');
        if (i < 0) return body;
        String s = body.substring(i + 1).trim();
        int cut = s.indexOf('（');
        if (cut > 0) s = s.substring(0, cut).trim();
        if (s.length() > 28) s = s.substring(0, 28);
        return s;
    }

    private void bump(Map<String, Integer> m, String k) {
        Integer v = m.get(k);
        m.put(k, v == null ? 1 : v + 1);
    }

    private int parseInt(String s) {
        try {
            return Integer.parseInt(s.trim());
        } catch (Throwable t) {
            return 0;
        }
    }

    // ---------------------------------------------------------------- 渲染

    private void render(Stats st, String raw) {
        boolean empty = (st.ok == 0 && st.fail == 0 && st.skip == 0);
        tvEmpty.setVisibility(empty ? View.VISIBLE : View.GONE);
        chart.setVisibility(empty ? View.INVISIBLE : View.VISIBLE);

        int total = st.ok + st.fail;
        String rate = total == 0 ? "—" : String.format("%.1f%%", st.ok * 100.0 / total);

        StringBuilder sb = new StringBuilder();
        sb.append(I18n.t("成功 %d 次", "%d successful", st.ok)).append(" · ")
                .append(I18n.t("失败 %d 次", "%d failed", st.fail)).append('\n');
        sb.append(I18n.t("成功率 %s", "Success rate %s", rate));
        if (!st.totals.isEmpty()) {
            sb.append(" · ").append(I18n.t("中位 %d ms · P95 %d ms",
                    "median %d ms · P95 %d ms", percentile(st.totals, 50), percentile(st.totals, 95)));
        }
        sb.append('\n');
        sb.append(I18n.t("跳过 %d 次（条件不满足时的正常跳过，不算失败）",
                "%d skipped (conditions not met — not a failure)", st.skip));
        if (st.leaves > 0) {
            sb.append('\n').append(I18n.t("断开恢复密码 %d 次", "PIN restored after leaving %d time(s)",
                    st.leaves));
        }
        tvSummary.setText(sb.toString());

        if (st.lastOkTime.isEmpty()) {
            tvLastOk.setText(I18n.t("最近一次成功解锁：无记录", "Last successful unlock: none"));
        } else {
            tvLastOk.setText(I18n.t("最近一次成功解锁：%s", "Last successful unlock: %s", st.lastOkTime));
        }

        // 柱状图：取日志里最近 7 个有记录的日子
        List<String> days = new ArrayList<>(st.days.keySet());
        if (days.size() > 7) days = days.subList(days.size() - 7, days.size());
        int[] vals = new int[days.size()];
        String[] labels = new String[days.size()];
        for (int i = 0; i < days.size(); i++) {
            vals[i] = st.days.get(days.get(i));
            String d = days.get(i);
            labels[i] = d.length() >= 5 ? d.substring(3) : d;
        }
        chart.setData(vals, labels);

        detailBox.removeAllViews();
        addRankBlock(I18n.t("触发来源", "What triggered it"), st.triggers);
        addRankBlock(I18n.t("跳过原因", "Why it was skipped"), st.skips);
        if (st.triggers.isEmpty() && st.skips.isEmpty()) {
            TextView t = new TextView(this);
            t.setText(I18n.t("日志里还没有可汇总的行。", "Nothing to summarise yet."));
            t.setTextSize(12);
            t.setTextColor(C_SUB);
            detailBox.addView(t);
        }
    }

    private void addRankBlock(String title, Map<String, Integer> m) {
        if (m.isEmpty()) return;
        TextView h = new TextView(this);
        h.setText(title);
        h.setTextSize(12);
        h.setTextColor(C_SUB);
        LinearLayout.LayoutParams lpH = new LinearLayout.LayoutParams(-1, -2);
        lpH.topMargin = dp(10);
        detailBox.addView(h, lpH);

        List<Map.Entry<String, Integer>> list = new ArrayList<>(m.entrySet());
        list.sort((a, b) -> b.getValue() - a.getValue());
        int n = Math.min(5, list.size());
        for (int i = 0; i < n; i++) {
            Map.Entry<String, Integer> e = list.get(i);
            LinearLayout r = new LinearLayout(this);
            r.setOrientation(LinearLayout.HORIZONTAL);
            r.setPadding(0, dp(4), 0, dp(4));
            TextView k = new TextView(this);
            k.setText(e.getKey());
            k.setTextSize(13);
            k.setTextColor(C_TEXT);
            r.addView(k, new LinearLayout.LayoutParams(0, -2, 1));
            TextView v = new TextView(this);
            v.setText(String.valueOf(e.getValue()));
            v.setTextSize(13);
            v.setTextColor(C_PRIMARY);
            v.getPaint().setFakeBoldText(true);
            r.addView(v);
            detailBox.addView(r);
        }
    }

    /** 线性插值分位数；列表原地排序，调用方不需保留原顺序 */
    private int percentile(List<Integer> v, int p) {
        if (v.isEmpty()) return 0;
        Collections.sort(v);
        if (v.size() == 1) return v.get(0);
        double idx = (p / 100.0) * (v.size() - 1);
        int lo = (int) Math.floor(idx);
        int hi = (int) Math.ceil(idx);
        if (lo == hi) return v.get(lo);
        double frac = idx - lo;
        return (int) Math.round(v.get(lo) * (1 - frac) + v.get(hi) * frac);
    }

    // ---------------------------------------------------------------- 小组件

    private LinearLayout card() {
        LinearLayout l = new LinearLayout(this);
        l.setOrientation(LinearLayout.VERTICAL);
        GradientDrawable g = new GradientDrawable();
        g.setColor(C_CARD);
        g.setCornerRadius(dp(16));
        l.setBackground(g);
        l.setPadding(dp(16), dp(14), dp(16), dp(14));
        l.setElevation(dp(1));
        return l;
    }

    private TextView sectionTitle(String s) {
        TextView t = new TextView(this);
        t.setText(s);
        t.setTextSize(15);
        t.setTextColor(C_TEXT);
        t.getPaint().setFakeBoldText(true);
        return t;
    }

    private Button textButton(String s) {
        Button b = new Button(this);
        b.setText(s);
        b.setAllCaps(false);
        b.setTextSize(13);
        b.setTextColor(C_PRIMARY);
        b.setBackground(null);
        return b;
    }

    private void addTo(LinearLayout parent, View child, int topMargin) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
        lp.topMargin = topMargin;
        parent.addView(child, lp);
    }

    @Override
    protected void onDestroy() {
        pool.shutdownNow();
        super.onDestroy();
    }

    /**
     * 近 7 天柱状图。手绘而不是引图表库：一个柱状图不值几 MB 依赖，
     * 也避免把 Kotlin / Compose 运行时拖进这个刻意保持精简的包。
     */
    private class BarChart extends View {
        private int[] values = new int[0];
        private String[] labels = new String[0];
        private final Paint pBar = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint pText = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint pGrid = new Paint(Paint.ANTI_ALIAS_FLAG);

        BarChart(Context c) {
            super(c);
            pBar.setColor(C_PRIMARY);
            pText.setColor(C_SUB);
            pText.setTextSize(dp(10));
            pText.setTextAlign(Paint.Align.CENTER);
            pGrid.setColor(C_LINE);
            pGrid.setStrokeWidth(1f);
        }

        void setData(int[] v, String[] l) {
            values = v == null ? new int[0] : v;
            labels = l == null ? new String[0] : l;
            invalidate();
        }

        @Override
        protected void onDraw(Canvas canvas) {
            super.onDraw(canvas);
            int w = getWidth();
            int h = getHeight();
            int padTop = dp(16);
            int padBottom = dp(18);
            int plotH = h - padTop - padBottom;
            if (plotH <= 0 || values.length == 0) return;

            int max = 1;
            for (int v : values) if (v > max) max = v;

            // 三条水平参考线，避免空图看不出来
            for (int i = 1; i <= 3; i++) {
                float y = padTop + plotH * (1f - i / 3f);
                canvas.drawLine(dp(2), y, w - dp(2), y, pGrid);
            }

            float slot = (float) w / values.length;
            float barW = Math.min(slot * 0.52f, dp(30));
            for (int i = 0; i < values.length; i++) {
                float cx = slot * i + slot / 2f;
                float bh = plotH * ((float) values[i] / max);
                if (values[i] > 0 && bh < dp(2)) bh = dp(2);
                float left = cx - barW / 2f;
                float top = padTop + plotH - bh;
                RectF r = new RectF(left, top, left + barW, padTop + plotH);
                canvas.drawRoundRect(r, dp(4), dp(4), pBar);
                if (values[i] > 0) {
                    pText.setColor(C_TEXT);
                    canvas.drawText(String.valueOf(values[i]), cx, top - dp(4), pText);
                    pText.setColor(C_SUB);
                }
                if (i < labels.length) {
                    canvas.drawText(labels[i], cx, h - dp(4), pText);
                }
            }
        }
    }
}
