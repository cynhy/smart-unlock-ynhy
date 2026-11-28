package com.watchunlock.app;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;

import java.io.File;
import java.io.FileNotFoundException;

/**
 * 极小的文件共享 Provider：只暴露 cache/diag 目录下的只读文件。
 *
 * 为什么不用 androidx.core 的 FileProvider：这个包刻意不引 androidx / Kotlin，
 * 为了一个「导出诊断包」拖进几 MB 依赖不划算，而这件事本身只有 openFile 一个真需求。
 *
 * 安全边界：
 * - exported=false，只能通过 Intent 的 FLAG_GRANT_READ_URI_PERMISSION 临时授权访问
 * - 只允许 cache/diag 下的单层文件名，显式拒绝路径穿越
 * - 只读，不提供写入/删除
 */
public class DiagProvider extends ContentProvider {

    public static final String AUTHORITY = "com.watchunlock.app.diag";

    /** 诊断包目录（与 DiagActivity 共用） */
    public static File dir(Context c) {
        File d = new File(c.getCacheDir(), "diag");
        if (!d.exists()) d.mkdirs();
        return d;
    }

    public static Uri uriFor(Context c, File f) {
        return new Uri.Builder().scheme("content").authority(AUTHORITY)
                .appendPath(f.getName()).build();
    }

    @Override
    public boolean onCreate() {
        return true;
    }

    @Override
    public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
        Context c = getContext();
        if (c == null) throw new FileNotFoundException("no context");
        String name = uri.getLastPathSegment();
        if (name == null || name.isEmpty() || name.contains("/") || name.contains("..")) {
            throw new FileNotFoundException("bad name");
        }
        File base = dir(c);
        File f = new File(base, name);
        try {
            if (!f.getParentFile().getCanonicalPath().equals(base.getCanonicalPath())) {
                throw new FileNotFoundException("outside diag dir");
            }
        } catch (java.io.IOException e) {
            throw new FileNotFoundException("canonical failed");
        }
        if (!f.isFile()) throw new FileNotFoundException("missing file");
        return ParcelFileDescriptor.open(f, ParcelFileDescriptor.MODE_READ_ONLY);
    }

    @Override
    public String getType(Uri uri) {
        String n = uri.getLastPathSegment();
        return n != null && n.endsWith(".zip") ? "application/zip" : "text/plain";
    }

    @Override
    public Cursor query(Uri uri, String[] projection, String selection,
                        String[] selectionArgs, String sortOrder) {
        return null;
    }

    @Override
    public Uri insert(Uri uri, ContentValues values) {
        return null;
    }

    @Override
    public int delete(Uri uri, String selection, String[] selectionArgs) {
        return 0;
    }

    @Override
    public int update(Uri uri, ContentValues values, String selection, String[] selectionArgs) {
        return 0;
    }
}
