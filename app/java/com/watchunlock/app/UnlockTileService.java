package com.watchunlock.app;

import android.graphics.drawable.Icon;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.service.quicksettings.Tile;
import android.service.quicksettings.TileService;
import android.widget.Toast;

import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * 通知栏快捷磁贴：随手暂停 / 恢复自动解锁。
 *
 * 交互约定（按需求定死）：
 * - 点击全程静默：不发通知、不弹横幅、不响鈴；状态只体现在磁贴自身（变灰 / 副标题）。
 * - 磁贴功能在应用里可以关掉；关掉后磁贴变「不可用」，点击也不执行任何操作。
 * - 唯一会出声的情况是「点了但真的失败了」（授权不可用等）——否则用户会以为坏了。
 *
 * 为什么不做成「开关运行/停止」：停止守护要写 wantRunning 并停前台服务，
 * 磁贴误触的代价太大。这里只做「临时暂停 N 秒」，超时自动恢复，误触也能自愈。
 */
public class UnlockTileService extends TileService {

    /** 磁贴点击暂停的时长：1 小时，与主界面「暂停 1 小时」一致 */
    private static final int PAUSE_SECONDS = 3600;

    private final Handler ui = new Handler(Looper.getMainLooper());
    private ExecutorService bg;

    @Override
    public void onCreate() {
        super.onCreate();
        I18n.init(this);
        Privilege.init(this);
        bg = Executors.newSingleThreadExecutor();
    }

    @Override
    public void onDestroy() {
        if (bg != null) bg.shutdownNow();
        super.onDestroy();
    }

    @Override
    public void onStartListening() {
        super.onStartListening();
        refresh();
    }

    @Override
    public void onClick() {
        super.onClick();
        if (!Prefs.tileEnabled(this)) {
            // 用户自己在应用里关掉了磁贴：说明一句，避免「点了没反应 = 坏了」
            toast(I18n.t("磁贴已在应用里关闭", "The tile is turned off in the app"));
            refresh();
            return;
        }
        if (bg == null || bg.isShutdown()) bg = Executors.newSingleThreadExecutor();
        bg.execute(() -> {
            String err = null;
            try {
                if (!Privilege.ensureReady()) {
                    err = I18n.t("授权不可用（%s），无法暂停", "Privilege unavailable (%s)",
                            Privilege.modeLabel());
                } else {
                    Scripts.Report r = pausedNow() ? Scripts.resume() : Scripts.pause(PAUSE_SECONDS);
                    if (!r.ok) err = I18n.t("操作未生效：%s", "Did not take effect: %s", r.text);
                }
            } catch (Throwable t) {
                err = t.getClass().getSimpleName();
            }
            final String e = err;
            ui.post(() -> {
                if (e != null) toast(e);
                refresh();
            });
        });
    }

    /** 当前是否处于暂停中（读守护写的 wu.state） */
    private boolean pausedNow() {
        try {
            Map<String, String> st = Scripts.state();
            long until = 0;
            try {
                until = Long.parseLong(st.containsKey("pause_until") ? st.get("pause_until") : "0");
            } catch (Throwable ignored) {
            }
            return until > System.currentTimeMillis() / 1000L;
        } catch (Throwable t) {
            return false;
        }
    }

    /** 后台读状态，主线程写磁贴 —— 读状态会走 Shizuku，不能在主线程做 */
    private void refresh() {
        Tile t = getQsTile();
        if (t == null) return;

        if (!Prefs.tileEnabled(this)) {
            t.setState(Tile.STATE_UNAVAILABLE);
            t.setLabel(I18n.t("自动解锁（已关闭）", "Auto unlock (off)"));
            if (Build.VERSION.SDK_INT >= 29) {
                t.setSubtitle(I18n.t("在应用里打开磁贴", "Enable the tile in the app"));
            }
            t.setIcon(Icon.createWithResource(this, R.drawable.ic_stat));
            t.updateTile();
            return;
        }

        if (bg == null || bg.isShutdown()) bg = Executors.newSingleThreadExecutor();
        bg.execute(() -> {
            boolean ready;
            boolean paused = false;
            try {
                ready = Privilege.isReady();
                if (ready) paused = pausedNow();
            } catch (Throwable t2) {
                ready = false;
            }
            final boolean fReady = ready;
            final boolean fPaused = paused;
            ui.post(() -> applyTile(fReady, fPaused));
        });
    }

    private void applyTile(boolean ready, boolean paused) {
        Tile t = getQsTile();
        if (t == null) return;
        t.setIcon(Icon.createWithResource(this, R.drawable.ic_stat));
        t.setLabel(I18n.t("自动解锁", "Auto unlock"));
        if (!ready) {
            t.setState(Tile.STATE_UNAVAILABLE);
            if (Build.VERSION.SDK_INT >= 29) {
                t.setSubtitle(I18n.t("授权不可用", "Privilege unavailable"));
            }
        } else if (paused) {
            t.setState(Tile.STATE_INACTIVE);
            if (Build.VERSION.SDK_INT >= 29) {
                t.setSubtitle(I18n.t("已暂停，点按恢复", "Paused — tap to resume"));
            }
        } else {
            t.setState(Tile.STATE_ACTIVE);
            if (Build.VERSION.SDK_INT >= 29) {
                t.setSubtitle(I18n.t("运行中，点按暂停 1 小时", "Running — tap to pause for 1 hour"));
            }
        }
        t.updateTile();
    }

    private void toast(final String s) {
        ui.post(() -> {
            try {
                Toast.makeText(this, s, Toast.LENGTH_SHORT).show();
            } catch (Throwable ignored) {
            }
        });
    }

    /** 供系统「长按磁贴」等场景使用（当前未声明偏好页，保留空实现避免误报） */
    @Override
    public void onTileAdded() {
        super.onTileAdded();
        refresh();
    }

    @Override
    public void onTileRemoved() {
        super.onTileRemoved();
    }
}
