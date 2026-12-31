package home.simple.tv;

/** One physical input on the TV. */
final class Port {
    static final int HDMI = 0, AV = 1, TUNER = 2, OTHER = 3;
    static final int UNKNOWN = 0, CONNECTED = 1, EMPTY = 2;

    final String id;
    final int kind;
    String label;
    String device = "";         // name of the HDMI device, if it reports one
    int state = UNKNOWN;

    Port(String id, int kind, String label) {
        this.id = id;
        this.kind = kind;
        this.label = label;
    }
}
