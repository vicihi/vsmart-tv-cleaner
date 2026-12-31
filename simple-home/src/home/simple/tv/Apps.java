package home.simple.tv;

import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;
import android.graphics.Bitmap;
import android.graphics.BitmapShader;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.RectF;
import android.graphics.Shader;
import android.graphics.Typeface;
import android.graphics.drawable.Drawable;
import android.text.TextPaint;
import android.text.TextUtils;
import java.text.Collator;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.Comparator;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;

/** Finds installed apps, remembers their order, and paints their tiles. */
final class Apps {
    private Apps() {}

    static List<App> query(Context context) {
        PackageManager pm = context.getPackageManager();
        List<App> apps = new ArrayList<>();
        Set<String> seen = new HashSet<>();
        seen.add(context.getPackageName());

        Set<String> tvPackages = new HashSet<>();
        for (ResolveInfo r : find(pm, Intent.CATEGORY_LEANBACK_LAUNCHER)) {
            if (seen.contains(r.activityInfo.packageName)) continue;
            tvPackages.add(r.activityInfo.packageName);
            apps.add(make(pm, r, true));
        }
        seen.addAll(tvPackages);
        // Phone-style apps you installed yourself have no TV entry, so add those too.
        for (ResolveInfo r : find(pm, Intent.CATEGORY_LAUNCHER)) {
            boolean system = (r.activityInfo.applicationInfo.flags & ApplicationInfo.FLAG_SYSTEM) != 0;
            if (!system && seen.add(r.activityInfo.packageName)) apps.add(make(pm, r, false));
        }
        return apps;
    }

    private static List<ResolveInfo> find(PackageManager pm, String category) {
        return pm.queryIntentActivities(new Intent(Intent.ACTION_MAIN).addCategory(category), 0);
    }

    private static App make(PackageManager pm, ResolveInfo r, boolean tvEntry) {
        CharSequence label = r.loadLabel(pm);
        String name = label == null || label.length() == 0 ? r.activityInfo.packageName : label.toString();
        return new App(r.activityInfo.packageName, r.activityInfo.name, name, tvEntry, r);
    }

    // ------------------------------------------------------------ first-run choice

    /**
     * The first time this version runs, only the chosen apps stay on the home screen.
     * The rest go to "Hidden apps". After that, your own changes are kept.
     */
    static void chooseOnce(List<App> apps, SharedPreferences prefs) {
        if (prefs.getInt("chosen", 0) >= 1 || apps.isEmpty()) return;
        boolean any = false;
        for (App app : apps) any |= rank(app) >= 0;
        if (any) {              // never leave the home screen empty
            for (App app : apps) app.hidden = rank(app) < 0;
            final Collator collator = Collator.getInstance();
            Collections.sort(apps, new Comparator<App>() {
                @Override public int compare(App a, App b) {
                    int x = rank(a), y = rank(b);
                    if (x < 0) x = Integer.MAX_VALUE;
                    if (y < 0) y = Integer.MAX_VALUE;
                    return x != y ? (x < y ? -1 : 1) : collator.compare(a.label, b.label);
                }
            });
            save(apps, prefs);
        }
        prefs.edit().putInt("chosen", 1).apply();
    }

    /** Position on the home screen, or -1 for apps that were not chosen. Change this list to taste. */
    static int rank(App app) {
        String pkg = app.pkg.toLowerCase(Locale.ROOT);
        String name = app.label.toLowerCase(Locale.ROOT).replaceAll("[^\\p{L}\\p{Nd}]", "");
        if (pkg.contains("vtvgo") || name.startsWith("vtvgo")) return 0;
        if (pkg.contains("mytvnet") || name.startsWith("mytv")) return 1;
        if (pkg.equals("com.google.android.youtube.tv") || name.equals("youtube")) return 2;
        if (pkg.contains("spotify") || name.startsWith("spotify")) return 3;
        if (pkg.contains("crossyroad") || name.startsWith("crossyroad")) return 4;
        if (pkg.equals("com.android.vending")) return 5;        // Google Play Store
        if (pkg.startsWith("org.videolan") || name.startsWith("vlc")) return 6;
        return -1;
    }

    // ------------------------------------------------------------ saved order

    /** Applies the saved order. New apps go last, in alphabetical order. */
    static void arrange(List<App> apps, SharedPreferences prefs) {
        final List<String> order = Arrays.asList(prefs.getString("order", "").split("\n"));
        List<String> hidden = Arrays.asList(prefs.getString("hidden", "").split("\n"));
        for (App app : apps) app.hidden = hidden.contains(app.key());
        final Collator collator = Collator.getInstance();
        Collections.sort(apps, new Comparator<App>() {
            @Override public int compare(App a, App b) {
                int x = order.indexOf(a.key()), y = order.indexOf(b.key());
                if (x < 0) x = Integer.MAX_VALUE;
                if (y < 0) y = Integer.MAX_VALUE;
                return x != y ? (x < y ? -1 : 1) : collator.compare(a.label, b.label);
            }
        });
    }

    static void save(List<App> apps, SharedPreferences prefs) {
        List<String> order = new ArrayList<>(), hidden = new ArrayList<>();
        for (App app : apps) {
            order.add(app.key());
            if (app.hidden) hidden.add(app.key());
        }
        prefs.edit().putString("order", TextUtils.join("\n", order))
                .putString("hidden", TextUtils.join("\n", hidden)).apply();
    }

    // ------------------------------------------------------------ tile pictures

    /** Paints one tile. Runs on the background thread. */
    static Bitmap paint(PackageManager pm, App app, int w, int h) {
        Bitmap flat = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888);
        Canvas canvas = new Canvas(flat);
        canvas.drawColor(HomeView.TILE);
        Drawable banner = app.info.activityInfo.loadBanner(pm);
        if (banner != null) {
            float iw = Math.max(1, banner.getIntrinsicWidth()), ih = Math.max(1, banner.getIntrinsicHeight());
            float scale = Math.max(w / iw, h / ih);
            int dw = Math.round(iw * scale), dh = Math.round(ih * scale);
            int x = (w - dw) / 2, y = (h - dh) / 2;
            banner.setBounds(x, y, x + dw, y + dh);
            banner.draw(canvas);
        } else {
            int icon = Math.round(h * 0.46f), top = Math.round(h * 0.14f);
            Drawable d = app.info.loadIcon(pm);
            if (d != null) {
                d.setBounds((w - icon) / 2, top, (w + icon) / 2, top + icon);
                d.draw(canvas);
            }
            TextPaint text = new TextPaint(Paint.ANTI_ALIAS_FLAG);
            text.setColor(HomeView.TEXT);
            text.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
            text.setTextSize(h * 0.165f);
            text.setTextAlign(Paint.Align.CENTER);
            String label = TextUtils.ellipsize(app.label, text, w * 0.88f, TextUtils.TruncateAt.END).toString();
            canvas.drawText(label, w / 2f, h * 0.84f, text);
        }

        Bitmap tile = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888);
        Paint cut = new Paint(Paint.ANTI_ALIAS_FLAG);
        cut.setShader(new BitmapShader(flat, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP));
        float r = h * HomeView.CORNER;
        new Canvas(tile).drawRoundRect(new RectF(0, 0, w, h), r, r, cut);
        return tile;
    }
}
