package home.simple.tv;

import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.media.tv.TvInputInfo;
import android.media.tv.TvInputManager;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.List;

/** Reads the TV's HDMI, AV and antenna inputs. */
final class Ports {
    private Ports() {}

    static List<Port> read(Context context, TvInputManager tv) {
        List<Port> ports = new ArrayList<>();
        if (tv == null) return ports;
        List<TvInputInfo> all = tv.getTvInputList();
        if (all == null) return ports;

        boolean tuner = false;
        for (TvInputInfo info : all) {
            if (isHidden(context, info) || info.getParentId() != null) continue;
            if (info.isPassthroughInput()) {
                Port port = new Port(info.getId(), kindOf(info.getType()), labelOf(context, info));
                port.state = stateOf(tv, info.getId());
                ports.add(port);
            } else if (!tuner && info.getType() == TvInputInfo.TYPE_TUNER && isSystem(info)) {
                tuner = true;   // antenna and cable open the same live TV app
                ports.add(new Port(info.getId(), Port.TUNER, context.getString(R.string.live_tv)));
            }
        }
        // A named HDMI device (for example a console) is listed as a child of its port.
        for (TvInputInfo info : all) {
            if (info.getParentId() == null) continue;
            for (Port port : ports) {
                if (port.id.equals(info.getParentId())) {
                    port.device = labelOf(context, info);
                    if (port.state != Port.CONNECTED) port.state = stateOf(tv, info.getId());
                }
            }
        }
        Collections.sort(ports, new Comparator<Port>() {
            @Override public int compare(Port a, Port b) {
                return a.kind != b.kind ? a.kind - b.kind : a.label.compareToIgnoreCase(b.label);
            }
        });
        numberDuplicates(ports);
        return ports;
    }

    /** Some TVs call every port just "HDMI". */
    private static void numberDuplicates(List<Port> ports) {
        for (int i = 0; i < ports.size(); i++) {
            String name = ports.get(i).label;
            int n = 1;
            for (int j = i + 1; j < ports.size(); j++) {
                if (ports.get(j).label.equals(name)) ports.get(j).label = name + " " + (++n);
            }
            if (n > 1) ports.get(i).label = name + " 1";
        }
    }

    private static int kindOf(int type) {
        switch (type) {
            case TvInputInfo.TYPE_HDMI: return Port.HDMI;
            case TvInputInfo.TYPE_COMPOSITE:
            case TvInputInfo.TYPE_COMPONENT:
            case TvInputInfo.TYPE_SVIDEO: return Port.AV;
            default: return Port.OTHER;
        }
    }

    private static int stateOf(TvInputManager tv, String id) {
        try {
            return tv.getInputState(id) == TvInputManager.INPUT_STATE_DISCONNECTED
                    ? Port.EMPTY : Port.CONNECTED;
        } catch (RuntimeException e) {
            return Port.UNKNOWN;
        }
    }

    private static boolean isSystem(TvInputInfo info) {
        return info.getServiceInfo() != null && info.getServiceInfo().applicationInfo != null
                && (info.getServiceInfo().applicationInfo.flags & ApplicationInfo.FLAG_SYSTEM) != 0;
    }

    private static String labelOf(Context context, TvInputInfo info) {
        CharSequence label = (CharSequence) call(info, "loadCustomLabel", context);
        if (label == null || label.length() == 0) label = info.loadLabel(context);
        return label == null || label.length() == 0 ? "HDMI" : label.toString();
    }

    private static boolean isHidden(Context context, TvInputInfo info) {
        return Boolean.TRUE.equals(call(info, "isHidden", context));
    }

    /** These two methods arrived in Android 7, after the SDK this is compiled with. */
    private static Object call(TvInputInfo info, String method, Context context) {
        try {
            return TvInputInfo.class.getMethod(method, Context.class).invoke(info, context);
        } catch (ReflectiveOperationException | RuntimeException e) {
            return null;
        }
    }
}
