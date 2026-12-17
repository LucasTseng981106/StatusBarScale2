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
    <application android:label="SB Scale" android:allowBackup="false">
        <meta-data android:name="xposedmodule" android:value="true" />
        <meta-data android:name="xposeddescription" android:value="Enlarge status bar clock, battery and icons" />
        <meta-data android:name="xposedminversion" android:value="93" />
        <meta-data android:name="xposedscope" android:resource="@array/xposed_scope" />
    </application>
</manifest>
__EOF__
mkdir -p "app/src/main/res/values"
cat > "app/src/main/res/values/arrays.xml" <<'__EOF__'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <string-array name="xposed_scope">
        <item>android</item>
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

import android.content.res.Resources;
import android.content.res.TypedArray;

import java.util.concurrent.ConcurrentHashMap;
import java.util.regex.Pattern;

import de.robv.android.xposed.IXposedHookLoadPackage;
import de.robv.android.xposed.XC_MethodHook;
import de.robv.android.xposed.XposedBridge;
import de.robv.android.xposed.callbacks.XC_LoadPackage;

public class Hook implements IXposedHookLoadPackage {
    static final float S = BuildConfig.SCALE;
    static final ConcurrentHashMap<Integer, Float> CACHE = new ConcurrentHashMap<>();
    static boolean sysServer = false;

    // system_server: only the status bar height (keeps window insets in sync with SystemUI)
    static final Pattern SYS = Pattern.compile("^status_bar_height(_.*)?$");
    // SystemUI: clock / icon / battery / signal sizes + status bar height
    static final Pattern UI_INC = Pattern.compile(
            "^status_bar_height(_.*)?$"
            + "|^(status_bar|statusbar|battery|signal|wifi|mobile|system_icon).*"
            + "(clock_size|icon_size|icon_drawing_size|icon_width|icon_height|battery.*(size|width|height)|text_size)"
            + "|^battery.*(size|width|height)");
    static final Pattern UI_EXC = Pattern.compile(
            "padding|margin|notification|keyguard|lockscreen|qs_|quick|shelf|ongoing|chip|privacy|ambient|heads_up|gesture|min_|max_");

    static float factor(Resources res, int id) {
        Float c = CACHE.get(id);
        if (c != null) return c;
        float f = 1f;
        try {
            if ("dimen".equals(res.getResourceTypeName(id))) {
                String n = res.getResourceEntryName(id);
                boolean m = sysServer
                        ? SYS.matcher(n).find()
                        : (UI_INC.matcher(n).find() && !UI_EXC.matcher(n).find());
                if (m) {
                    f = S;
                    XposedBridge.log("SbScale: scaling " + n + " x" + S);
                }
            }
        } catch (Throwable ignored) { }
        CACHE.put(id, f);
        return f;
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
        boolean isSys = "android".equals(lpparam.packageName);
        boolean isUi = "com.android.systemui".equals(lpparam.packageName);
        if (!isSys && !isUi) return;
        sysServer = isSys;
        XposedBridge.log("SbScale: loaded in " + lpparam.packageName + ", scale=" + S);

        for (String m : new String[]{"getDimensionPixelSize", "getDimension", "getDimensionPixelOffset"}) {
            XposedBridge.hookAllMethods(Resources.class, m, RES_HOOK);
        }
        if (isUi) {
            for (String m : new String[]{"getDimensionPixelSize", "getDimension", "getDimensionPixelOffset", "getLayoutDimension"}) {
                XposedBridge.hookAllMethods(TypedArray.class, m, TA_HOOK);
            }
        }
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
