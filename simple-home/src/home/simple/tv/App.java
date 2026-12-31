package home.simple.tv;

import android.content.pm.ResolveInfo;
import android.graphics.Bitmap;

/** One app tile. */
final class App {
    final String pkg;
    final String cls;
    final String label;
    final boolean tvEntry;      // has a real TV launcher entry
    final ResolveInfo info;
    boolean hidden;
    Bitmap art;                 // tile picture, null until painted
    boolean artFresh;           // false when the picture may be out of date

    App(String pkg, String cls, String label, boolean tvEntry, ResolveInfo info) {
        this.pkg = pkg;
        this.cls = cls;
        this.label = label;
        this.tvEntry = tvEntry;
        this.info = info;
    }

    String key() {
        return pkg + "/" + cls;
    }
}
