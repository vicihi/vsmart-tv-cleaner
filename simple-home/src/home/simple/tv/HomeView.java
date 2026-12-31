package home.simple.tv;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.Rect;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.text.TextPaint;
import android.text.TextUtils;
import android.text.format.DateFormat;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.View;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Date;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * The whole home screen, drawn in a single view so there is very little for the TV to do.
 *
 * Left: clock, the TV's ports, settings. Right: apps.
 * All sizes are in units of 1/960 of the screen width, so 720p, 1080p and 4K look the same.
 */
final class HomeView extends View {

    interface Host {
        void openApp(App app);
        void openPort(Port port);
        void openSettings();
        void openWifi();
        void openInfo(App app);
        void saveLayout(List<App> apps);
        void needArt();
    }

    // Colours: dim blue-grey room, one warm lamp for the focus, mint for a live port.
    static final int PANEL = 0xFF213140, TILE = 0xFF2C3F51;
    static final int TEXT = 0xFFEDF2F5, MUTED = 0xFF9FB2C1;
    static final int LAMP = 0xFFFFD98A, ON_LAMP = 0xFF18222D, LIVE = 0xFF86E0BC;
    static final float CORNER = 0.07f;      // tile corner, as a share of its height

    private static final float RAIL_W = 252, RAIL_X = 24, ITEM_W = 212, ITEM_H = 44, ITEM_GAP = 4;
    private static final float PORTS_TOP = 128, BOTTOM = 516;
    private static final float GRID_X = 284, GRID_W = 640, GRID_TOP = 30, GRID_BOTTOM = 510, GAP = 16;

    private static final int SETTINGS = 0, WIFI = 1, HIDDEN = 2;

    private final Host host;
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint picture = new Paint(Paint.FILTER_BITMAP_FLAG);
    private final TextPaint text = new TextPaint(
            Paint.ANTI_ALIAS_FLAG | Paint.SUBPIXEL_TEXT_FLAG | Paint.LINEAR_TEXT_FLAG);
    private final Typeface light = Typeface.create("sans-serif-light", Typeface.NORMAL);
    private final Typeface regular = Typeface.create("sans-serif", Typeface.NORMAL);
    private final Typeface medium = Typeface.create("sans-serif-medium", Typeface.NORMAL);
    private final RectF box = new RectF();
    private final Path path = new Path();

    private List<App> all = new ArrayList<>();
    private List<App> shown = new ArrayList<>();
    private List<Port> ports = new ArrayList<>();
    private boolean appsLoaded, portsLoaded;
    private boolean showHidden;             // the grid lists hidden apps instead

    private float unit;                     // pixels per layout unit
    private int columns = 3;
    private boolean onRail;                 // the highlight is on the left side
    private int rail, tile;                 // highlighted row and tile
    private float scroll, scrollTarget;
    private boolean moving;                 // an app is being moved
    private boolean okDown, okHeld;

    private int[] menu;                     // text of each open menu row, or null
    private int menuRow;

    private String clock = "", date = "";

    HomeView(Context context, Host host) {
        super(context);
        this.host = host;
        unit = context.getResources().getDisplayMetrics().widthPixels / 960f;
        updateClock();
    }

    @Override protected void onSizeChanged(int w, int h, int oldW, int oldH) {
        super.onSizeChanged(w, h, oldW, oldH);
        if (w > 0 && w / 960f != unit) {
            unit = w / 960f;
            host.needArt();
        }
    }

    // ------------------------------------------------------------ data

    void setApps(List<App> apps) {
        App selected = selectedApp();
        Map<String, App> old = new HashMap<>();
        for (App app : all) old.put(app.key(), app);
        for (App app : apps) {      // keep the old picture until the new one is ready
            App before = old.get(app.key());
            if (before != null) app.art = before.art;
        }
        all = apps;
        appsLoaded = true;
        moving = false;
        menu = null;
        rebuild();
        if (selected != null) {
            for (int i = 0; i < shown.size(); i++) {
                if (shown.get(i).key().equals(selected.key())) tile = i;
            }
        }
        follow(false);
        invalidate();
    }

    List<App> shownApps() {
        return shown;
    }

    void setPorts(List<Port> list) {
        boolean onSetting = onRail && rail >= ports.size();
        int setting = rail - ports.size();
        ports = list;
        portsLoaded = true;
        if (onSetting) rail = ports.size() + setting;
        rail = clamp(rail, railCount());
        invalidate();
    }

    void updateClock() {
        Date now = new Date();
        Locale locale = Locale.getDefault();
        boolean h24 = DateFormat.is24HourFormat(getContext());
        clock = new SimpleDateFormat(h24 ? "HH:mm" : "h:mm", locale).format(now);
        date = new SimpleDateFormat(DateFormat.getBestDateTimePattern(locale, "EEEEdMMMM"), locale).format(now);
        invalidate();
    }

    /** Back to the first app, with nothing open. */
    void reset() {
        menu = null;
        finishMove();
        showHidden = false;
        onRail = false;
        tile = 0;
        rebuild();
        follow(true);
        invalidate();
    }

    private void rebuild() {
        List<App> next = new ArrayList<>();
        for (App app : all) if (app.hidden == showHidden) next.add(app);
        if (showHidden && next.isEmpty()) {
            showHidden = false;
            rebuild();
            return;
        }
        shown = next;
        columns = visibleCount() <= 9 ? 3 : 4;
        tile = clamp(tile, shown.size());
        rail = clamp(rail, railCount());
        if (shown.isEmpty() && appsLoaded) onRail = true;
        host.needArt();
    }

    /** Based on the normal apps only, so tiles keep one size in every view. */
    private int visibleCount() {
        int n = 0;
        for (App app : all) if (!app.hidden) n++;
        return n;
    }

    private int hiddenCount() {
        return all.size() - visibleCount();
    }

    private int railCount() {
        return ports.size() + (hiddenCount() > 0 ? 3 : 2);
    }

    private App selectedApp() {
        return tile < shown.size() ? shown.get(tile) : null;
    }

    private static int clamp(int i, int size) {
        return Math.max(0, Math.min(i, size - 1));
    }

    // ------------------------------------------------------------ geometry (layout units)

    private float tileW() { return (GRID_W - (columns - 1) * GAP) / columns; }
    private float tileH() { return tileW() * 9 / 16; }

    int artWidth()  { return Math.round(tileW() * unit); }
    int artHeight() { return Math.round(tileH() * unit); }

    private float tileX(int i) { return GRID_X + (i % columns) * (tileW() + GAP); }
    private float tileY(int i) { return GRID_TOP + (i / columns) * (tileH() + GAP) - scroll; }

    private float railH() {     // rows shrink a little when a TV has many ports
        int rows = railCount();
        float room = BOTTOM - PORTS_TOP - 20 - rows * ITEM_GAP;
        return Math.min(ITEM_H, room / rows);
    }

    private float railY(int i) {
        float step = railH() + ITEM_GAP;
        return i < ports.size() ? PORTS_TOP + i * step : BOTTOM - (railCount() - i) * step;
    }

    /** Scrolls so the highlighted tile is fully visible. */
    private void follow(boolean smooth) {
        float step = tileH() + GAP;
        int rows = (shown.size() + columns - 1) / columns;
        float max = Math.max(0, rows * step - GAP - (GRID_BOTTOM - GRID_TOP));
        float top = (tile / columns) * step, bottom = top + tileH();
        float target = scrollTarget;
        if (top < target) target = top;
        if (bottom > target + GRID_BOTTOM - GRID_TOP) target = bottom - (GRID_BOTTOM - GRID_TOP);
        scrollTarget = Math.max(0, Math.min(target, max));
        if (!smooth) scroll = scrollTarget;
        invalidate();
    }

    // ------------------------------------------------------------ remote control

    boolean onKey(KeyEvent event) {
        boolean down = event.getAction() == KeyEvent.ACTION_DOWN;
        switch (event.getKeyCode()) {
            case KeyEvent.KEYCODE_DPAD_LEFT:  if (down) move(-1, 0); return true;
            case KeyEvent.KEYCODE_DPAD_RIGHT: if (down) move(1, 0);  return true;
            case KeyEvent.KEYCODE_DPAD_UP:    if (down) move(0, -1); return true;
            case KeyEvent.KEYCODE_DPAD_DOWN:  if (down) move(0, 1);  return true;
            case KeyEvent.KEYCODE_MENU:       if (!down) openMenu(); return true;
            case KeyEvent.KEYCODE_DPAD_CENTER:
            case KeyEvent.KEYCODE_ENTER:
            case KeyEvent.KEYCODE_NUMPAD_ENTER:
            case KeyEvent.KEYCODE_BUTTON_A:
                if (down && event.getRepeatCount() == 0) {
                    okDown = true;
                    okHeld = false;
                } else if (down && okDown && !okHeld
                        && (event.isLongPress() || event.getRepeatCount() >= 8)) {
                    okHeld = true;
                    openMenu();
                } else if (!down) {
                    if (okDown && !okHeld && !event.isCanceled()) press();
                    okDown = false;
                }
                return true;
            default:
                return false;
        }
    }

    private void move(int dx, int dy) {
        if (menu != null) {
            menuRow = clamp(menuRow + dy, menu.length);
        } else if (moving) {
            int to = neighbour(dx, dy);
            if (to != tile) {
                swap(shown.get(tile), shown.get(to));
                Collections.swap(shown, tile, to);
                tile = to;
                follow(true);
            }
        } else if (onRail) {
            if (dx > 0 && !shown.isEmpty()) {
                onRail = false;
                follow(true);
            } else {
                rail = clamp(rail + dy, railCount());
            }
        } else if (dx < 0 && tile % columns == 0) {
            enterRail();
        } else {
            tile = neighbour(dx, dy);
            follow(true);
        }
        announce();
        invalidate();
    }

    private int neighbour(int dx, int dy) {
        int n = shown.size(), column = tile % columns;
        if (dx < 0) return column > 0 ? tile - 1 : tile;
        if (dx > 0) return column < columns - 1 && tile + 1 < n ? tile + 1 : tile;
        if (dy < 0) return tile >= columns ? tile - columns : tile;
        if (dy > 0) {
            if (tile + columns < n) return tile + columns;
            boolean rowBelow = (n - 1) / columns > tile / columns;
            return rowBelow && !moving ? n - 1 : tile;
        }
        return tile;
    }

    /** Goes to the row on the left that is closest in height. */
    private void enterRail() {
        float y = tileY(tile) + scroll - scrollTarget + tileH() / 2, best = Float.MAX_VALUE;
        for (int i = 0; i < railCount(); i++) {
            float distance = Math.abs(railY(i) + railH() / 2 - y);
            if (distance < best) {
                best = distance;
                rail = i;
            }
        }
        onRail = true;
    }

    private void swap(App a, App b) {
        Collections.swap(all, all.indexOf(a), all.indexOf(b));
    }

    private void press() {
        if (menu != null) {
            chooseMenu();
        } else if (moving) {
            finishMove();
        } else if (!onRail) {
            App app = selectedApp();
            if (app != null) host.openApp(app);
        } else if (rail < ports.size()) {
            host.openPort(ports.get(rail));
        } else {
            switch (rail - ports.size()) {
                case SETTINGS: host.openSettings(); break;
                case WIFI: host.openWifi(); break;
                case HIDDEN: toggleHidden(); break;
                default: break;
            }
        }
        invalidate();
    }

    /** Returns true when something was closed. */
    boolean back() {
        if (menu != null) menu = null;
        else if (moving) finishMove();
        else if (showHidden) toggleHidden();
        else if (onRail && !shown.isEmpty()) onRail = false;
        else if (tile != 0) {
            tile = 0;
            follow(true);
        } else return false;
        invalidate();
        return true;
    }

    private void toggleHidden() {
        showHidden = !showHidden;
        tile = 0;
        rebuild();
        onRail = shown.isEmpty();
        follow(false);
    }

    private void finishMove() {
        if (moving) host.saveLayout(all);
        moving = false;
    }

    // ------------------------------------------------------------ app menu

    private void openMenu() {
        if (onRail || moving || menu != null || selectedApp() == null) return;
        menu = showHidden
                ? new int[] {R.string.menu_show, R.string.menu_info}
                : new int[] {R.string.menu_move, R.string.menu_hide, R.string.menu_info};
        menuRow = 0;
        announce();
        invalidate();
    }

    private void chooseMenu() {
        int choice = menu[menuRow];
        App app = selectedApp();
        menu = null;
        if (app == null) return;
        if (choice == R.string.menu_move) {
            moving = true;
        } else if (choice == R.string.menu_info) {
            host.openInfo(app);
        } else {
            app.hidden = choice == R.string.menu_hide;
            rebuild();
            follow(false);
            host.saveLayout(all);
        }
    }

    /** Reads the highlighted item aloud when a screen reader is on. */
    @SuppressWarnings("deprecation")
    private void announce() {
        String words;
        if (menu != null) words = getContext().getString(menu[menuRow]);
        else if (!onRail) words = selectedApp() == null ? null : selectedApp().label;
        else if (rail < ports.size()) words = ports.get(rail).label + " " + ports.get(rail).device;
        else words = settingName(rail - ports.size());
        if (words != null) announceForAccessibility(words);
    }

    // ------------------------------------------------------------ mouse-style remotes

    @SuppressWarnings("ClickableViewAccessibility")
    @Override public boolean onTouchEvent(MotionEvent event) {
        if (event.getAction() != MotionEvent.ACTION_UP) return true;
        float x = event.getX() / unit, y = event.getY() / unit;
        if (menu != null || moving) {
            back();
            return true;
        }
        for (int i = 0; i < railCount(); i++) {
            if (x >= RAIL_X && x <= RAIL_X + ITEM_W && y >= railY(i) && y <= railY(i) + railH()) {
                onRail = true;
                rail = i;
                press();
                return true;
            }
        }
        for (int i = 0; i < shown.size(); i++) {
            if (x >= tileX(i) && x <= tileX(i) + tileW() && y >= tileY(i) && y <= tileY(i) + tileH()) {
                onRail = false;
                tile = i;
                press();
                return true;
            }
        }
        return true;
    }

    // ------------------------------------------------------------ drawing

    @Override protected void onDraw(Canvas canvas) {
        if (Math.abs(scrollTarget - scroll) > 0.5f) {
            scroll += (scrollTarget - scroll) * 0.35f;
            postInvalidateOnAnimation();
        } else {
            scroll = scrollTarget;
        }
        canvas.save();
        canvas.scale(unit, unit);
        drawGrid(canvas);
        drawRail(canvas);
        if (menu != null) drawMenu(canvas);
        canvas.restore();
    }

    private void drawRail(Canvas canvas) {
        fill(canvas, 0, 0, RAIL_W, 540, 0, PANEL);
        write(canvas, clock, RAIL_X + 12, 76, 50, light, TEXT, ITEM_W);
        write(canvas, date, RAIL_X + 13, 101, 14.5f, regular, MUTED, ITEM_W);

        if (ports.isEmpty() && portsLoaded) {
            paragraph(canvas, getContext().getString(R.string.no_ports), RAIL_X + 13, PORTS_TOP + 18, ITEM_W - 20);
        }
        float h = railH();
        for (int i = 0; i < railCount(); i++) {
            float y = railY(i), middle = y + h / 2;
            boolean focus = onRail && i == rail;
            if (focus) fill(canvas, RAIL_X, y, RAIL_X + ITEM_W, y + h, 8, LAMP);
            int ink = focus ? ON_LAMP : TEXT, quiet = focus ? ON_LAMP : MUTED;
            float iconX = RAIL_X + 30, textX = RAIL_X + 58, room = ITEM_W - 66;

            if (i < ports.size()) {
                Port port = ports.get(i);
                boolean live = port.state == Port.CONNECTED;
                drawPort(canvas, port.kind, iconX, middle, live, focus ? ON_LAMP : live ? LIVE : MUTED);
                if (port.device.isEmpty()) {
                    write(canvas, port.label, textX, middle + 6, 17, medium, ink, room);
                } else {
                    write(canvas, port.label, textX, middle - 1.5f, 16, medium, ink, room);
                    write(canvas, port.device, textX, middle + 14, 12.5f, regular, quiet, room);
                }
            } else {
                int item = i - ports.size();
                drawSetting(canvas, item, iconX, middle, quiet);
                write(canvas, settingName(item), textX, middle + 6, 17, medium, ink, room);
            }
        }
    }

    private String settingName(int item) {
        if (item == SETTINGS) return getContext().getString(R.string.settings);
        if (item == WIFI) return getContext().getString(R.string.wifi);
        return showHidden ? getContext().getString(R.string.back_to_apps)
                : getContext().getString(R.string.hidden_apps, hiddenCount());
    }

    private void drawGrid(Canvas canvas) {
        float w = tileW(), h = tileH(), r = h * CORNER;
        if (shown.isEmpty()) {
            if (appsLoaded) write(canvas, getContext().getString(R.string.no_apps),
                    GRID_X, GRID_TOP + 30, 17, regular, MUTED, GRID_W);
            return;
        }
        for (int i = 0; i < shown.size(); i++) {
            float x = tileX(i), y = tileY(i);
            if (y > 540 || y + h < 0) continue;
            App app = shown.get(i);
            boolean focus = !onRail && i == tile;
            if (focus) {        // a solid frame around the picture, never over it
                fill(canvas, x - 6, y - 6, x + w + 6, y + h + 6, r + 6, LAMP);
                fill(canvas, x - 2, y - 2, x + w + 2, y + h + 2, r + 2, ON_LAMP);
            }
            if (app.art != null) {
                box.set(x, y, x + w, y + h);
                canvas.drawBitmap(app.art, (Rect) null, box, picture);
            } else {
                fill(canvas, x, y, x + w, y + h, r, TILE);
                text.setTextAlign(Paint.Align.CENTER);
                write(canvas, app.label, x + w / 2, y + h / 2 + 5, 14, medium, TEXT, w - 16);
                text.setTextAlign(Paint.Align.LEFT);
            }
        }
        if (moving) {
            String help = getContext().getString(R.string.move_help);
            setText(15, medium, ON_LAMP);
            float tw = text.measureText(help) + 32, x = GRID_X + (GRID_W - tw) / 2;
            fill(canvas, x, 486, x + tw, 520, 8, LAMP);
            canvas.drawText(help, x + 16, 508, text);
        }
    }

    private void drawMenu(Canvas canvas) {
        App app = selectedApp();
        if (app == null) return;
        float w = 236, rowH = 40, h = 46 + menu.length * rowH + 8;
        float x = tileX(tile) + tileW() + 14;
        if (x + w > GRID_X + GRID_W + 12) x = tileX(tile) - w - 14;     // no room on the right
        x = Math.max(GRID_X - 12, x);
        float y = Math.max(20, Math.min(tileY(tile), 520 - h));
        fill(canvas, x - 2, y - 2, x + w + 2, y + h + 2, 12, ON_LAMP);
        fill(canvas, x, y, x + w, y + h, 10, PANEL);
        write(canvas, app.label, x + 20, y + 29, 14.5f, regular, MUTED, w - 40);
        for (int i = 0; i < menu.length; i++) {
            float top = y + 46 + i * rowH;
            boolean focus = i == menuRow;
            if (focus) fill(canvas, x + 8, top, x + w - 8, top + rowH, 7, LAMP);
            write(canvas, getContext().getString(menu[i]), x + 20, top + 26, 16, medium,
                    focus ? ON_LAMP : TEXT, w - 40);
        }
    }

    // ------------------------------------------------------------ icons

    /** Ports look like the sockets on the back of the TV. Filled means something is plugged in. */
    private void drawPort(Canvas canvas, int kind, float x, float y, boolean live, int color) {
        paint.setColor(color);
        paint.setStyle(live ? Paint.Style.FILL_AND_STROKE : Paint.Style.STROKE);
        paint.setStrokeWidth(1.8f);
        paint.setStrokeJoin(Paint.Join.ROUND);
        if (kind == Port.HDMI) {
            path.reset();
            path.moveTo(x - 13, y - 5.5f);
            path.lineTo(x + 13, y - 5.5f);
            path.lineTo(x + 13, y + 1);
            path.lineTo(x + 8.5f, y + 5.5f);
            path.lineTo(x - 8.5f, y + 5.5f);
            path.lineTo(x - 13, y + 1);
            path.close();
            canvas.drawPath(path, paint);
        } else if (kind == Port.OTHER) {
            box.set(x - 12, y - 6, x + 12, y + 6);
            canvas.drawRoundRect(box, 3, 3, paint);
        } else {                // round sockets: AV and antenna
            paint.setStyle(Paint.Style.STROKE);
            canvas.drawCircle(x, y, 9, paint);
            paint.setStyle(live || kind == Port.TUNER ? Paint.Style.FILL : Paint.Style.STROKE);
            canvas.drawCircle(x, y, kind == Port.TUNER ? 2.4f : 4, paint);
        }
        paint.setStyle(Paint.Style.FILL);
    }

    private void drawSetting(Canvas canvas, int item, float x, float y, int color) {
        paint.setColor(color);
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(1.8f);
        paint.setStrokeCap(Paint.Cap.ROUND);
        if (item == SETTINGS) {                     // two sliders
            canvas.drawLine(x - 10, y - 5, x - 1, y - 5, paint);
            canvas.drawLine(x + 7, y - 5, x + 10, y - 5, paint);
            canvas.drawCircle(x + 3, y - 5, 3, paint);
            canvas.drawLine(x - 10, y + 5, x - 7, y + 5, paint);
            canvas.drawLine(x + 1, y + 5, x + 10, y + 5, paint);
            canvas.drawCircle(x - 3, y + 5, 3, paint);
        } else if (item == WIFI) {                  // waves
            for (int i = 1; i <= 2; i++) {
                float r = i * 6;
                box.set(x - r, y + 6 - r, x + r, y + 6 + r);
                canvas.drawArc(box, 225, 90, false, paint);
            }
            paint.setStyle(Paint.Style.FILL);
            canvas.drawCircle(x, y + 5.5f, 1.8f, paint);
        } else {                                    // stacked tiles
            box.set(x - 9, y - 7, x + 4, y + 2);
            canvas.drawRoundRect(box, 2, 2, paint);
            canvas.drawLine(x - 3, y + 7, x + 9, y + 7, paint);
            canvas.drawLine(x + 9, y + 7, x + 9, y - 2, paint);
        }
        paint.setStrokeCap(Paint.Cap.BUTT);
        paint.setStyle(Paint.Style.FILL);
    }

    // ------------------------------------------------------------ drawing helpers

    private void fill(Canvas canvas, float l, float t, float r, float b, float corner, int color) {
        paint.setStyle(Paint.Style.FILL);
        paint.setColor(color);
        if (corner == 0) {
            canvas.drawRect(l, t, r, b, paint);
        } else {
            box.set(l, t, r, b);
            canvas.drawRoundRect(box, corner, corner, paint);
        }
    }

    private void setText(float size, Typeface face, int color) {
        text.setTextSize(size);
        text.setTypeface(face);
        text.setColor(color);
    }

    private void write(Canvas canvas, String s, float x, float y, float size, Typeface face,
                       int color, float room) {
        setText(size, face, color);
        CharSequence fit = text.measureText(s) <= room ? s
                : TextUtils.ellipsize(s, text, room, TextUtils.TruncateAt.END);
        canvas.drawText(fit.toString(), x, y, text);
    }

    private void paragraph(Canvas canvas, String s, float x, float y, float room) {
        setText(13.5f, regular, MUTED);
        StringBuilder line = new StringBuilder();
        for (String word : s.split(" ")) {
            if (line.length() > 0 && text.measureText(line + " " + word) > room) {
                canvas.drawText(line.toString(), x, y, text);
                y += 19;
                line.setLength(0);
            }
            if (line.length() > 0) line.append(' ');
            line.append(word);
        }
        canvas.drawText(line.toString(), x, y, text);
    }
}
