package home.simple.tv;

import android.app.Activity;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.SharedPreferences;
import android.graphics.Bitmap;
import android.media.tv.TvContract;
import android.media.tv.TvInputManager;
import android.net.Uri;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.view.KeyEvent;
import android.widget.Toast;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** The home screen. It loads apps and ports, and opens what you choose. */
public final class HomeActivity extends Activity implements HomeView.Host {
    private final Handler ui = new Handler(Looper.getMainLooper());
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private SharedPreferences prefs;
    private TvInputManager tv;
    private HomeView view;
    private volatile int appsId;    // newest app scan; older ones are ignored
    private volatile int artId;     // newest round of tile painting
    private volatile int portsId;   // newest read of the ports

    private final Runnable reloadApps = new Runnable() {
        @Override public void run() {
            loadApps();
        }
    };

    /** One app update sends several of these, so wait for the last one. */
    private final BroadcastReceiver appsChanged = new BroadcastReceiver() {
        @Override public void onReceive(Context context, Intent intent) {
            ui.removeCallbacks(reloadApps);
            ui.postDelayed(reloadApps, 500);
        }
    };

    private final BroadcastReceiver minutePassed = new BroadcastReceiver() {
        @Override public void onReceive(Context context, Intent intent) {
            view.updateClock();
        }
    };

    private final TvInputManager.TvInputCallback portsChanged = new TvInputManager.TvInputCallback() {
        @Override public void onInputStateChanged(String id, int state) { loadPorts(); }
        @Override public void onInputAdded(String id) { loadPorts(); }
        @Override public void onInputRemoved(String id) { loadPorts(); }
        public void onInputUpdated(String id) { loadPorts(); }     // Android 7 and newer
    };

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        prefs = getSharedPreferences("home", MODE_PRIVATE);
        view = new HomeView(this, this);
        setContentView(view);

        IntentFilter filter = new IntentFilter(Intent.ACTION_PACKAGE_ADDED);
        filter.addAction(Intent.ACTION_PACKAGE_REMOVED);
        filter.addAction(Intent.ACTION_PACKAGE_CHANGED);
        filter.addDataScheme("package");
        registerReceiver(appsChanged, filter);

        tv = (TvInputManager) getSystemService(TV_INPUT_SERVICE);
        if (tv != null) tv.registerCallback(portsChanged, ui);
        loadApps();

        if (!prefs.getBoolean("hint", false)) {
            Toast.makeText(this, R.string.first_hint, Toast.LENGTH_LONG).show();
            prefs.edit().putBoolean("hint", true).apply();
        }
    }

    @Override protected void onStart() {
        super.onStart();
        IntentFilter filter = new IntentFilter(Intent.ACTION_TIME_TICK);
        filter.addAction(Intent.ACTION_TIME_CHANGED);
        filter.addAction(Intent.ACTION_TIMEZONE_CHANGED);
        registerReceiver(minutePassed, filter);
        view.updateClock();
        loadPorts();
    }

    @Override protected void onStop() {
        unregisterReceiver(minutePassed);
        super.onStop();
    }

    @Override protected void onDestroy() {
        appsId++;
        artId++;
        portsId++;
        unregisterReceiver(appsChanged);
        ui.removeCallbacks(reloadApps);
        if (tv != null) tv.unregisterCallback(portsChanged);
        worker.shutdownNow();
        super.onDestroy();
    }

    /** Pressing Home while already home goes back to the first app. */
    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        view.reset();
    }

    @Override public void onBackPressed() {
        view.back();    // never leaves the home screen
    }

    @Override public boolean dispatchKeyEvent(KeyEvent event) {
        return view.onKey(event) || super.dispatchKeyEvent(event);
    }

    // ------------------------------------------------------------ loading

    /** Runs in the background, so a slow TV does not delay the Home button. */
    private void loadPorts() {
        if (worker.isShutdown()) return;    // a late event after the screen closed
        final int id = ++portsId;
        worker.execute(new Runnable() {
            @Override public void run() {
                if (id != portsId) return;
                final List<Port> ports;
                try {
                    ports = Ports.read(HomeActivity.this, tv);
                } catch (RuntimeException e) {
                    android.util.Log.w("SimpleHome", "Could not read ports", e);
                    return;
                }
                ui.post(new Runnable() {
                    @Override public void run() {
                        if (id == portsId) view.setPorts(ports);
                    }
                });
            }
        });
    }

    private void loadApps() {
        final int id = ++appsId;
        worker.execute(new Runnable() {
            @Override public void run() {
                if (id != appsId) return;
                final List<App> apps = Apps.query(HomeActivity.this);
                ui.post(new Runnable() {
                    @Override public void run() {
                        if (id != appsId) return;
                        Apps.chooseOnce(apps, prefs);
                        Apps.arrange(apps, prefs);
                        view.setApps(apps);
                    }
                });
            }
        });
    }

    /** Paints the tiles that are on screen and not painted yet. Hidden apps wait until you open them. */
    @Override public void needArt() {
        final int id = ++artId;
        final int w = view.artWidth(), h = view.artHeight();
        for (final App app : view.shownApps()) {
            if (app.art != null && app.artFresh && app.art.getWidth() == w && app.art.getHeight() == h) continue;
            worker.execute(new Runnable() {
                @Override public void run() {
                    if (id != artId) return;
                    final Bitmap art;
                    try {
                        art = Apps.paint(getPackageManager(), app, w, h);
                    } catch (RuntimeException | OutOfMemoryError e) {
                        return;     // the tile keeps showing the app's name
                    }
                    ui.post(new Runnable() {
                        @Override public void run() {
                            if (id != artId) return;
                            app.art = art;
                            app.artFresh = true;
                            view.invalidate();
                        }
                    });
                }
            });
        }
    }

    // ------------------------------------------------------------ opening things

    @Override public void openApp(App app) {
        Intent intent = new Intent(Intent.ACTION_MAIN)
                .addCategory(app.tvEntry ? Intent.CATEGORY_LEANBACK_LAUNCHER : Intent.CATEGORY_LAUNCHER)
                .setClassName(app.pkg, app.cls)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED);
        if (!open(intent)) toast(getString(R.string.cannot_open, app.label));
    }

    @Override public void openPort(Port port) {
        boolean done;
        if (port.kind == Port.TUNER) {
            done = open(new Intent(Intent.ACTION_VIEW, TvContract.buildChannelsUriForInput(port.id)))
                    || open(new Intent(Intent.ACTION_VIEW, TvContract.Channels.CONTENT_URI));
        } else {
            done = open(new Intent(Intent.ACTION_VIEW,
                    TvContract.buildChannelUriForPassthroughInput(port.id)));
        }
        if (!done) toast(getString(R.string.cannot_open_port, port.label));
    }

    @Override public void openSettings() {
        if (!open(new Intent(Settings.ACTION_SETTINGS))) {
            toast(getString(R.string.cannot_open, getString(R.string.settings)));
        }
    }

    @Override public void openWifi() {
        if (!open(new Intent(Settings.ACTION_WIFI_SETTINGS))) openSettings();
    }

    @Override public void openInfo(App app) {
        if (!open(new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.fromParts("package", app.pkg, null)))) openSettings();
    }

    @Override public void saveLayout(List<App> apps) {
        Apps.save(apps, prefs);
    }

    private boolean open(Intent intent) {
        try {
            startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
            return true;
        } catch (RuntimeException e) {      // missing app or no permission
            return false;
        }
    }

    private void toast(String text) {
        Toast.makeText(this, text, Toast.LENGTH_LONG).show();
    }
}
