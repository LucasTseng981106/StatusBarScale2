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
    buildFeatures { buildConfig = true }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
}
dependencies { compileOnly(project(":stub")) }
__EOF__
mkdir -p "app/src/main"
cat > "app/src/main/AndroidManifest.xml" <<'__EOF__'
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <uses-permission android:name="android.permission.WRITE_SETTINGS" />
    <application android:label="SB Scale" android:allowBackup="false" android:theme="@android:style/Theme.Material.NoActionBar">
        <meta-data android:name="xposedmodule" android:value="true" />
        <meta-data android:name="xposeddescription" android:value="Enlarge status bar clock, battery and icons (SystemUI only)" />
        <meta-data android:name="xposedminversion" android:value="93" />
        <meta-data android:name="xposedscope" android:resource="@array/xposed_scope" />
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

import android.content.ContentResolver;
import android.content.Context;
import android.content.res.Resources;
import android.content.res.TypedArray;
import android.provider.Settings;

import java.util.concurrent.ConcurrentHashMap;
import java.util.regex.Pattern;

import de.robv.android.xposed.IXposedHookLoadPackage;
import de.robv.android.xposed.XC_MethodHook;
import de.robv.android.xposed.XposedBridge;
import de.robv.android.xposed.callbacks.XC_LoadPackage;

public class Hook implements IXposedHookLoadPackage {
    static final String KEY = "sbscale_pct";
    static final ConcurrentHashMap<Integer, Boolean> MATCH = new ConcurrentHashMap<>();
    static volatile float scaleValue = BuildConfig.SCALE;
    static volatile boolean loaded = false;

    // SystemUI only: clock / icon / battery / signal sizes. Status bar height is NOT touched.
    static final Pattern UI_INC = Pattern.compile(
            "^(status_bar|statusbar|battery|signal|wifi|mobile|system_icon).*"
            + "(clock_size|icon_size|icon_drawing_size|icon_width|icon_height|icons_height|battery.*(size|width|height)|text_size)"
            + "|^battery.*(size|width|height)");
    static final Pattern UI_EXC = Pattern.compile(
            "^status_bar_height|padding|margin|notification|keyguard|lockscreen|qs_|quick|shelf|ongoing|chip|privacy|ambient|heads_up|gesture|min_|max_");

    /** Scale in percent, read from Settings.System (written by the module app). */
    static float currentScale() {
        if (!loaded) {
            try {
                Object app = Class.forName("android.app.ActivityThread").getMethod("currentApplication").invoke(null);
                if (app != null) {
                    ContentResolver cr = ((Context) app).getContentResolver();
                    int pct = Settings.System.getInt(cr, KEY, Math.round(BuildConfig.SCALE * 100f));
                    scaleValue = Math.max(0.5f, Math.min(3f, pct / 100f));
                    loaded = true;
                    XposedBridge.log("SbScale: scale=" + scaleValue);
                }
            } catch (Throwable ignored) { }
        }
        return scaleValue;
    }

    static float factor(Resources res, int id) {
        Boolean m = MATCH.get(id);
        if (m == null) {
            boolean hit = false;
            try {
                if ("dimen".equals(res.getResourceTypeName(id))) {
                    String n = res.getResourceEntryName(id);
                    hit = UI_INC.matcher(n).find() && !UI_EXC.matcher(n).find();
                    if (hit) XposedBridge.log("SbScale: matched " + n);
                }
            } catch (Throwable ignored) { }
            MATCH.put(id, hit);
            m = hit;
        }
        return m ? currentScale() : 1f;
    }

    static Object scale(Object r, float f, boolean positiveOnly) {
        if (r instanceof Integer) {
            int v = (Integer) r;
            if (v <= 0 && positiveOnly) return r;
            return Math.max(1, Math.round(v * f));
        }
        if (r instanceof Float) return ((Float) r) * f;
        return r;
    }

    static final XC_MethodHook RES_HOOK = new XC_MethodHook() {
        @Override
        protected void afterHookedMethod(MethodHookParam p) {
            try {
                if (p.args == null || p.args.length < 1 || !(p.args[0] instanceof Integer)) return;
                int id = (Integer) p.args[0];
                if (id == 0) return;
                float f = factor((Resources) p.thisObject, id);
                if (f != 1f) p.setResult(scale(p.getResult(), f, true));
            } catch (Throwable ignored) { }
        }
    };

    static final XC_MethodHook TA_HOOK = new XC_MethodHook() {
        @Override
        protected void afterHookedMethod(MethodHookParam p) {
            try {
                if (p.args == null || p.args.length < 1 || !(p.args[0] instanceof Integer)) return;
                TypedArray ta = (TypedArray) p.thisObject;
                int id = ta.getResourceId((Integer) p.args[0], 0);
                if (id == 0) return;
                float f = factor(ta.getResources(), id);
                if (f != 1f) p.setResult(scale(p.getResult(), f, true));
            } catch (Throwable ignored) { }
        }
    };

    @Override
    public void handleLoadPackage(XC_LoadPackage.LoadPackageParam lpparam) throws Throwable {
        if (!"com.android.systemui".equals(lpparam.packageName)) return;
        XposedBridge.log("SbScale: loaded in SystemUI");
        for (String m : new String[]{"getDimensionPixelSize", "getDimension", "getDimensionPixelOffset"}) {
            XposedBridge.hookAllMethods(Resources.class, m, RES_HOOK);
        }
        for (String m : new String[]{"getDimensionPixelSize", "getDimension", "getDimensionPixelOffset", "getLayoutDimension"}) {
            XposedBridge.hookAllMethods(TypedArray.class, m, TA_HOOK);
        }
    }
}
__EOF__
mkdir -p "app/src/main/java/com/example/sbscale"
cat > "app/src/main/java/com/example/sbscale/MainActivity.java" <<'__EOF__'
package com.example.sbscale;

import android.app.Activity;
import android.content.Intent;
import android.graphics.Color;
import android.net.Uri;
import android.os.Bundle;
import android.provider.Settings;
import android.view.Gravity;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.SeekBar;
import android.widget.TextView;
import android.widget.Toast;

public class MainActivity extends Activity {
    static final String KEY = "sbscale_pct";
    int pct;
    TextView label;

    int dp(int x) { return (int) (x * getResources().getDisplayMetrics().density); }

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        getWindow().setStatusBarColor(Color.parseColor("#0F1115"));
        getWindow().setNavigationBarColor(Color.parseColor("#0F1115"));
        pct = Settings.System.getInt(getContentResolver(), KEY, Math.round(BuildConfig.SCALE * 100f));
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

        TextView hint = new TextView(this);
        hint.setText("需要在 LSPosed 啟用本模組並勾選「系統介面」。套用會用 root 重啟 SystemUI，畫面會黑一下。");
        hint.setTextColor(Color.parseColor("#8A93A3"));
        hint.setTextSize(12);
        hint.setPadding(0, dp(24), 0, 0);
        root.addView(hint);

        setContentView(root);
        show();
    }

    void show() { label.setText(pct + "%"); }

    void apply() {
        if (!Settings.System.canWrite(this)) {
            Toast.makeText(this, "請先允許「修改系統設定」，回來再按一次", Toast.LENGTH_LONG).show();
            startActivity(new Intent(Settings.ACTION_MANAGE_WRITE_SETTINGS, Uri.parse("package:" + getPackageName())));
            return;
        }
        Settings.System.putInt(getContentResolver(), KEY, pct);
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
