package com.watchunlock.app;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.ColorFilter;
import android.graphics.LinearGradient;
import android.graphics.Paint;
import android.graphics.PixelFormat;
import android.graphics.RadialGradient;
import android.graphics.Rect;
import android.graphics.RectF;
import android.graphics.Shader;
import android.graphics.drawable.Drawable;

/**
 * 「更好的视觉」：近似毛玻璃。
 *
 * <p>为什么用渐变而不是系统模糊：本应用背景是纯色，模糊纯色仍是纯色，肉眼无变化。
 * 玻璃感的来源是三件事——背景有柔光可透、卡片半透明、边缘有高光。
 * 径向渐变本身足够柔和，所以不依赖 {@code RenderEffect}（API 31）与 AGSL（API 33），
 * 全版本可用；代价只是「真实折射」没有，但也不会带来逐帧渲染的功耗。
 *
 * <p>两张 Drawable 都是静态绘制：只在尺寸变化时重建 shader，滚动时背景不动、不重绘。
 */
public final class Glass {

    private Glass() {
    }

    /** 关闭玻璃时使用的底色，与 6.4.7 之前保持一致 */
    static final int BASE = 0xFFF3F4F6;

    /** 底层：浅灰底 + 三团柔和彩光，供半透明卡片透出 */
    public static Drawable backdrop(Context c) {
        return new Backdrop(c.getResources().getDisplayMetrics().density);
    }

    /** 卡片：半透明白 + 亮边 + 顶部高光 */
    public static Drawable card(Context c) {
        return new Card(c.getResources().getDisplayMetrics().density);
    }

    // ------------------------------------------------------------------ 背景

    private static final class Backdrop extends Drawable {

        private final float d;
        private final Paint base = new Paint();
        private final Paint[] blobs = new Paint[3];
        private final float[] spots = new float[9];
        private int lastW = -1;
        private int lastH = -1;

        Backdrop(float density) {
            d = density;
            base.setColor(BASE);
            for (int i = 0; i < blobs.length; i++) {
                blobs[i] = new Paint(Paint.ANTI_ALIAS_FLAG);
            }
        }

        @Override
        public void draw(Canvas cv) {
            Rect b = getBounds();
            if (b.isEmpty()) return;
            cv.drawRect(b, base);
            if (b.width() != lastW || b.height() != lastH) {
                lastW = b.width();
                lastH = b.height();
                build(b.width(), b.height());
            }
            for (int i = 0; i < blobs.length; i++) {
                int k = i * 3;
                cv.drawCircle(spots[k], spots[k + 1], spots[k + 2], blobs[i]);
            }
        }

        private void build(int w, int h) {
            float fw = w;
            float fh = h;
            // 左上淡蓝、右侧淡紫、左下淡青；半透明叠在浅灰上就是一层薄雾
            blob(0, fw * 0.12f, fh * 0.02f, fh * 0.58f, 0xC2C6DCF5);
            blob(1, fw * 0.94f, fh * 0.28f, fh * 0.52f, 0xA6DCCBF2);
            blob(2, fw * 0.04f, fh * 0.80f, fh * 0.48f, 0x9EC3E8DC);
        }

        private void blob(int i, float cx, float cy, float r, int color) {
            int k = i * 3;
            spots[k] = cx;
            spots[k + 1] = cy;
            spots[k + 2] = r;
            int clear = color & 0x00FFFFFF;
            int mid = clear | (((color >>> 24) / 2) << 24);
            blobs[i].setShader(new RadialGradient(cx, cy, r,
                    new int[]{color, mid, clear}, new float[]{0f, 0.55f, 1f},
                    Shader.TileMode.CLAMP));
        }

        @Override
        public void setAlpha(int a) {
        }

        @Override
        public void setColorFilter(ColorFilter cf) {
        }

        @Override
        public int getOpacity() {
            return PixelFormat.OPAQUE;
        }
    }

    // ------------------------------------------------------------------ 卡片

    private static final class Card extends Drawable {

        private final float d;
        private final Paint fill = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint edge = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint shine = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final RectF box = new RectF();
        /** 复用的临时矩形：draw() 里不能每次 new，滚动时会持续产生垃圾 */
        private final RectF tmp = new RectF();
        private int lastW = -1;
        private int lastH = -1;

        Card(float density) {
            d = density;
            fill.setStyle(Paint.Style.FILL);
            edge.setStyle(Paint.Style.STROKE);
            edge.setStrokeWidth(Math.max(1f, d * 0.8f));
            edge.setColor(0x5CFFFFFF);
            shine.setStyle(Paint.Style.FILL);
        }

        @Override
        public void draw(Canvas cv) {
            Rect b = getBounds();
            if (b.isEmpty()) return;
            box.set(b);
            float rad = 16 * d;
            if (b.width() != lastW || b.height() != lastH) {
                lastW = b.width();
                lastH = b.height();
                rebuild(b);
            }
            cv.drawRoundRect(box, rad, rad, fill);

            RectF e = tmp;
            e.set(b);
            float inset = edge.getStrokeWidth() / 2f;
            e.inset(inset, inset);
            cv.drawRoundRect(e, rad, rad, edge);

            // 顶部一道细亮线，两端渐隐：玻璃边缘反光的近似
            float hgt = Math.max(1f, d * 0.9f);
            RectF t = tmp;
            t.set(b.left + rad * 0.7f, b.top + d * 0.8f,
                    b.right - rad * 0.7f, b.top + d * 0.8f + hgt);
            cv.drawRoundRect(t, hgt, hgt, shine);
        }

        private void rebuild(Rect b) {
            // 上略亮、下略暗，制造一点厚度感
            fill.setShader(new LinearGradient(0, b.top, 0, b.bottom,
                    0xEBFFFFFF, 0xD2FFFFFF, Shader.TileMode.CLAMP));
            shine.setShader(new LinearGradient(b.left, 0, b.right, 0,
                    new int[]{0x00FFFFFF, 0xB8FFFFFF, 0x00FFFFFF},
                    new float[]{0f, 0.5f, 1f}, Shader.TileMode.CLAMP));
        }

        @Override
        public void setAlpha(int a) {
        }

        @Override
        public void setColorFilter(ColorFilter cf) {
        }

        @Override
        public int getOpacity() {
            return PixelFormat.TRANSLUCENT;
        }
    }
}
