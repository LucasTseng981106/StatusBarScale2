#!/bin/bash
set -e
mkdir -p "."
cat > "settings.gradle.kts" <<'__EOF__'
pluginManagement { repositories { google(); mavenCentral(); gradlePluginPortal() } }
dependencyResolutionManagement { repositories { google(); mavenCentral() } }
rootProject.name = "SbScale"
include(":app", ":stub")
__EOF__
mkdir -p "."
cat > "build.gradle.kts" <<'__EOF__'
plugins { id("com.android.application") version "8.5.2" apply false }
__EOF__
mkdir -p "."
cat > "gradle.properties" <<'__EOF__'
android.useAndroidX=true
org.gradle.jvmargs=-Xmx2g
__EOF__
mkdir -p "stub"
cat > "stub/build.gradle.kts" <<'__EOF__'
plugins { `java-library` }
java { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
__EOF__
mkdir -p "app"
cat > "app/build.gradle.kts" <<'__EOF__'
plugins { id("com.android.application") }
val sc = (project.findProperty("scale") as String?) ?: "1.25"
android {
    namespace = "com.example.sbscale"
    compileSdk = 35
    defaultConfig {
        applicationId = "com.example.sbscale"
        minSdk = 26
        targetSdk = 35
        versionCode = 1
        versionName = "1.0"
        buildConfigField("float", "SCALE", "${sc}f")
    }
    signingConfigs {
        create("fixed") {
            storeFile = file("../release-key.jks")
            storePassword = "android"
            keyAlias = "key"
            keyPassword = "android"
        }
    }
    buildTypes {
        getByName("debug") { signingConfig = signingConfigs.getByName("fixed") }
    }
    buildFeatures { buildConfig = true }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
}
dependencies { compileOnly(project(":stub")) }
__EOF__
mkdir -p "app/src/main"
cat > "app/src/main/AndroidManifest.xml" <<'__EOF__'
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <application android:label="SB Scale" android:allowBackup="false" android:theme="@android:style/Theme.Material.NoActionBar">
        <meta-data android:name="xposedmodule" android:value="true" />
        <meta-data android:name="xposeddescription" android:value="Status-bar-only DPI scale (SystemUI only)" />
        <meta-data android:name="xposedminversion" android:value="93" />
        <meta-data android:name="xposedscope" android:resource="@array/xposed_scope" />
        <provider android:name=".ConfigProvider" android:authorities="com.example.sbscale.cfg" android:exported="true" />
        <activity android:name=".MainActivity" android:exported="true">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity>
    </application>
</manifest>
__EOF__
mkdir -p "app/src/main/res/values"
cat > "app/src/main/res/values/arrays.xml" <<'__EOF__'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <string-array name="xposed_scope">
        <item>com.android.systemui</item>
    </string-array>
</resources>
__EOF__
mkdir -p "app/src/main/assets"
cat > "app/src/main/assets/xposed_init" <<'__EOF__'
com.example.sbscale.Hook
__EOF__
mkdir -p "app/src/main/java/com/example/sbscale"
cat > "app/src/main/java/com/example/sbscale/Hook.java" <<'__EOF__'
package com.example.sbscale;

import android.content.Context;
import android.database.Cursor;
import android.net.Uri;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.RelativeLayout;

import de.robv.android.xposed.IXposedHookLoadPackage;
import de.robv.android.xposed.XC_MethodHook;
import de.robv.android.xposed.XposedBridge;
import de.robv.android.xposed.callbacks.XC_LoadPackage;

/**
 * Status-bar-only "DPI": lay the status bar root view out in a (1/scale) sized space,
 * then scale it back up by `scale` with pivot (0,0). Everything inside (clock, icons,
 * battery, Compose content) grows together, like a higher density just for this view.
 */
public class Hook implements IXposedHookLoadPackage {
    static volatile float scaleValue = BuildConfig.SCALE;
    static volatile boolean loaded = false;
    static volatile boolean reading = false;
    static int attempts = 0;
    static Class<?> PSB;
    static Class<?> KG;
    static volatile boolean lockOn = false;

    /** Scale read from the module app's ContentProvider (content://com.example.sbscale.cfg/pct). */
    static float currentScale() {
        if (!loaded && !reading && attempts < 5) {
            reading = true;
            try {
                Object app = Class.forName("android.app.ActivityThread").getMethod("currentApplication").invoke(null);
                if (app != null) {
                    attempts++;
                    Cursor c = ((Context) app).getContentResolver()
                            .query(Uri.parse("content://com.example.sbscale.cfg/pct"), null, null, null, null);
                    if (c != null) {
                        try {
                            if (c.moveToFirst()) {
                                int li = c.getColumnIndex("lock");
                                lockOn = li >= 0 && c.getInt(li) == 1;
                                scaleValue = Math.max(1f, Math.min(3f, c.getInt(0) / 100f));
                                loaded = true;
                                XposedBridge.log("SbScale: scale=" + scaleValue + " lock=" + lockOn);
                            }
                        } finally { c.close(); }
                    }
                }
            } catch (Throwable t) {
                XposedBridge.log("SbScale: read failed " + t);
            } finally {
                reading = false;
            }
        }
        return scaleValue;
    }

    static int shrink(int spec, float s) {
        int mode = View.MeasureSpec.getMode(spec);
        if (mode == View.MeasureSpec.UNSPECIFIED) return spec;
        return View.MeasureSpec.makeMeasureSpec(Math.round(View.MeasureSpec.getSize(spec) / s), mode);
    }

    static final XC_MethodHook MEASURE = new XC_MethodHook() {
        @Override
        protected void beforeHookedMethod(MethodHookParam p) {
            try {
                if (PSB == null || !PSB.isInstance(p.thisObject)) return;
                float s = currentScale();
                if (s <= 1.001f) return;
                View v = (View) p.thisObject;
                p.args[0] = shrink((Integer) p.args[0], s);
                p.args[1] = shrink((Integer) p.args[1], s);
                if (v.getScaleX() != s || v.getPivotX() != 0f || v.getPivotY() != 0f) {
                    v.setPivotX(0f);
                    v.setPivotY(0f);
                    v.setScaleX(s);
                    v.setScaleY(s);
                    XposedBridge.log("SbScale: status bar scaled x" + s);
                }
            } catch (Throwable ignored) { }
        }
    };

    /**
     * The system sets the status bar's left/right insets (rounded corners, cutout) as padding in px.
     * Because we scale the whole view, divide left/right padding by the scale so the visible
     * margin stays the same as stock.
     */
    static final XC_MethodHook PADDING = new XC_MethodHook() {
        @Override
        protected void beforeHookedMethod(MethodHookParam p) {
            try {
                if (PSB == null || !PSB.isInstance(p.thisObject)) return;
                float s = currentScale();
                if (s <= 1.001f || p.args == null || p.args.length != 4) return;
                if (!(p.args[0] instanceof Integer) || !(p.args[2] instanceof Integer)) return;
                p.args[0] = Math.round(((Integer) p.args[0]) / s);
                p.args[2] = Math.round(((Integer) p.args[2]) / s);
            } catch (Throwable ignored) { }
        }
    };

    /** Lock screen: leave the container alone, scale right group about its right edge, others about their centre. */
    static final XC_MethodHook LAYOUT = new XC_MethodHook() {
        @Override
        protected void afterHookedMethod(MethodHookParam p) {
            try {
                if (KG == null || !KG.isInstance(p.thisObject)) return;
                float s = currentScale();
                if (!lockOn || s <= 1.001f) return;
                ViewGroup g = (ViewGroup) p.thisObject;
                int W = g.getWidth();
                for (int i = 0; i < g.getChildCount(); i++) {
                    View c = g.getChildAt(i);
                    int w = c.getWidth(), h = c.getHeight();
                    if (c.getVisibility() == View.GONE || w <= 0 || h <= 0) continue;
                    // right-aligned group keeps its right edge; everything else grows about its own centre
                    float px = c.getRight() > W * 0.85f ? w : w / 2f;
                    c.setPivotX(px);
                    c.setPivotY(h / 2f);
                    c.setScaleX(s);
                    c.setScaleY(s);
                }
            } catch (Throwable ignored) { }
        }
    };

    @Override
    public void handleLoadPackage(XC_LoadPackage.LoadPackageParam lpparam) throws Throwable {
        if (!"com.android.systemui".equals(lpparam.packageName)) return;
        try {
            PSB = lpparam.classLoader.loadClass("com.android.systemui.statusbar.phone.PhoneStatusBarView");
            XposedBridge.hookAllMethods(FrameLayout.class, "onMeasure", MEASURE);
            XposedBridge.hookAllMethods(View.class, "setPadding", PADDING);
            XposedBridge.hookAllMethods(View.class, "setPaddingRelative", PADDING);
            XposedBridge.log("SbScale: hooked PhoneStatusBarView measure + padding");
        } catch (Throwable t) {
            XposedBridge.log("SbScale: PhoneStatusBarView not found: " + t);
        }
        try {
            KG = lpparam.classLoader.loadClass("com.android.systemui.statusbar.phone.KeyguardStatusBarView");
            XposedBridge.hookAllMethods(RelativeLayout.class, "onLayout", LAYOUT);
            XposedBridge.hookAllMethods(FrameLayout.class, "onLayout", LAYOUT);
            XposedBridge.log("SbScale: found KeyguardStatusBarView, super=" + KG.getSuperclass().getName());
        } catch (Throwable t) {
            XposedBridge.log("SbScale: KeyguardStatusBarView not found: " + t);
        }
    }
}
__EOF__
mkdir -p "app/src/main/java/com/example/sbscale"
cat > "app/src/main/java/com/example/sbscale/ConfigProvider.java" <<'__EOF__'
package com.example.sbscale;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.net.Uri;

public class ConfigProvider extends ContentProvider {
    @Override public boolean onCreate() { return true; }

    @Override
    public Cursor query(Uri uri, String[] projection, String selection, String[] selectionArgs, String sortOrder) {
        int pct = getContext().getSharedPreferences("cfg", 0).getInt("pct", Math.round(BuildConfig.SCALE * 100f));
        MatrixCursor c = new MatrixCursor(new String[]{"pct", "lock"});
        int lock = getContext().getSharedPreferences("cfg", 0).getBoolean("lock", false) ? 1 : 0;
        c.addRow(new Object[]{pct, lock});
        return c;
    }

    @Override public String getType(Uri uri) { return null; }
    @Override public Uri insert(Uri uri, ContentValues values) { return null; }
    @Override public int delete(Uri uri, String selection, String[] selectionArgs) { return 0; }
    @Override public int update(Uri uri, ContentValues values, String selection, String[] selectionArgs) { return 0; }
}
__EOF__
mkdir -p "app/src/main/java/com/example/sbscale"
cat > "app/src/main/java/com/example/sbscale/MainActivity.java" <<'__EOF__'
package com.example.sbscale;

import android.app.Activity;
import android.graphics.Color;
import android.os.Bundle;
import android.view.Gravity;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.SeekBar;
import android.widget.TextView;
import android.widget.Toast;

public class MainActivity extends Activity {
    int pct;
    TextView label;

    int dp(int x) { return (int) (x * getResources().getDisplayMetrics().density); }

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        getWindow().setStatusBarColor(Color.parseColor("#0F1115"));
        getWindow().setNavigationBarColor(Color.parseColor("#0F1115"));
        pct = getSharedPreferences("cfg", 0).getInt("pct", Math.round(BuildConfig.SCALE * 100f));
        pct = Math.max(100, Math.min(200, pct));

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(Color.parseColor("#0F1115"));
        root.setPadding(dp(24), dp(64), dp(24), dp(24));

        TextView title = new TextView(this);
        title.setText("狀態列大小");
        title.setTextColor(Color.WHITE);
        title.setTextSize(26);
        root.addView(title);

        label = new TextView(this);
        label.setTextColor(Color.parseColor("#4C8DFF"));
        label.setTextSize(48);
        label.setGravity(Gravity.CENTER);
        label.setPadding(0, dp(40), 0, dp(16));
        root.addView(label);

        SeekBar bar = new SeekBar(this);
        bar.setMax(100);
        bar.setProgress(pct - 100);
        bar.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
            public void onProgressChanged(SeekBar s, int p, boolean u) { pct = 100 + p; show(); }
            public void onStartTrackingTouch(SeekBar s) {}
            public void onStopTrackingTouch(SeekBar s) {}
        });
        root.addView(bar);

        Button apply = new Button(this);
        apply.setText("套用（會重啟系統介面）");
        apply.setAllCaps(false);
        apply.setOnClickListener(v -> apply());
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, dp(54));
        lp.topMargin = dp(32);
        root.addView(apply, lp);

        Button reset = new Button(this);
        reset.setText("恢復 100%");
        reset.setAllCaps(false);
        reset.setOnClickListener(v -> { pct = 100; bar.setProgress(0); show(); apply(); });
        LinearLayout.LayoutParams lp2 = new LinearLayout.LayoutParams(-1, dp(54));
        lp2.topMargin = dp(12);
        root.addView(reset, lp2);

        android.widget.Switch lockSw = new android.widget.Switch(this);
        lockSw.setText("鎖定畫面也放大（實驗中）");
        lockSw.setTextColor(Color.WHITE);
        lockSw.setChecked(getSharedPreferences("cfg", 0).getBoolean("lock", false));
        lockSw.setOnCheckedChangeListener((v, on) -> getSharedPreferences("cfg", 0).edit().putBoolean("lock", on).commit());
        LinearLayout.LayoutParams lp3 = new LinearLayout.LayoutParams(-1, -2);
        lp3.topMargin = dp(24);
        root.addView(lockSw, lp3);

        TextView hint = new TextView(this);
        hint.setText("需要在 LSPosed 啟用本模組並勾選「系統介面」。套用會存下倍率並用 root 重啟 SystemUI，畫面會黑一下。");
        hint.setTextColor(Color.parseColor("#8A93A3"));
        hint.setTextSize(12);
        hint.setPadding(0, dp(24), 0, 0);
        root.addView(hint);

        setContentView(root);
        show();
    }

    void show() { label.setText(pct + "%"); }

    void apply() {
        getSharedPreferences("cfg", 0).edit().putInt("pct", pct).commit();
        new Thread(() -> {
            try {
                Runtime.getRuntime().exec(new String[]{"su", "-c", "killall com.android.systemui"}).waitFor();
            } catch (Exception e) {
                runOnUiThread(() -> Toast.makeText(this, "已儲存，但無法取得 root，請重開機生效", Toast.LENGTH_LONG).show());
            }
        }).start();
    }
}
__EOF__
mkdir -p "stub/src/main/java/de/robv/android/xposed"
cat > "stub/src/main/java/de/robv/android/xposed/IXposedHookLoadPackage.java" <<'__EOF__'
package de.robv.android.xposed;
import de.robv.android.xposed.callbacks.XC_LoadPackage;
public interface IXposedHookLoadPackage { void handleLoadPackage(XC_LoadPackage.LoadPackageParam lpparam) throws Throwable; }
__EOF__
mkdir -p "stub/src/main/java/de/robv/android/xposed/callbacks"
cat > "stub/src/main/java/de/robv/android/xposed/callbacks/XC_LoadPackage.java" <<'__EOF__'
package de.robv.android.xposed.callbacks;
public abstract class XC_LoadPackage {
    public static final class LoadPackageParam {
        public String packageName;
        public String processName;
        public ClassLoader classLoader;
        public boolean isFirstApplication;
    }
}
__EOF__
mkdir -p "stub/src/main/java/de/robv/android/xposed"
cat > "stub/src/main/java/de/robv/android/xposed/XC_MethodHook.java" <<'__EOF__'
package de.robv.android.xposed;
public abstract class XC_MethodHook {
    public XC_MethodHook() {}
    protected void beforeHookedMethod(MethodHookParam param) throws Throwable {}
    protected void afterHookedMethod(MethodHookParam param) throws Throwable {}
    public static class MethodHookParam {
        public java.lang.reflect.Member method;
        public Object thisObject;
        public Object[] args;
        public Object getResult() { return null; }
        public void setResult(Object result) {}
    }
    public class Unhook {}
}
__EOF__
mkdir -p "stub/src/main/java/de/robv/android/xposed"
cat > "stub/src/main/java/de/robv/android/xposed/XposedBridge.java" <<'__EOF__'
package de.robv.android.xposed;
import java.util.Set;
public final class XposedBridge {
    public static void log(String text) {}
    public static Set<XC_MethodHook.Unhook> hookAllMethods(Class<?> hookClass, String methodName, XC_MethodHook callback) { return null; }
}
__EOF__
