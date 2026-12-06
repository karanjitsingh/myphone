package local.myphone.share;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.util.Log;
import java.io.File;
import java.lang.reflect.Method;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.file.Files;

// Gets My Phone's program on the phone running again after the phone restarts.
// That program can only be started over debugging, so on a Wi-Fi network where the Mac has connected before,
// this turns wireless debugging on for a few minutes. Android doesn't ask on networks it already trusts.
// The Mac then reconnects, starts the program and turns wireless debugging off again; if it doesn't come, this does.
// Actions: after a restart or update; CHECK when Wi-Fi connects; TRUST from the Mac (this network is known); OFF after 3 minutes.
public class Restart extends BroadcastReceiver {
    static final String TAG = "MyPhoneRestart", PKG = "local.myphone.share", ME = PKG + ".Restart";

    @Override public void onReceive(final Context c, final Intent i) {
        final String action = i.getAction() == null ? "" : i.getAction();
        final Object pending = call(this, "goAsync"); // networking can't run on this thread
        new Thread() {
            public void run() {
                try { handle(c, action); } catch (Throwable t) { Log.w(TAG, "failed: " + t); }
                if (pending != null) call(pending, "finish");
            }
        }.start();
    }

    void handle(Context c, String action) throws Exception {
        if (action.endsWith(".OFF")) {
            if (prefs(c).getClass().getMethod("getBoolean", String.class, boolean.class).invoke(prefs(c), "turnedOn", false).equals(true)) {
                // With USB debugging off, turning this off too would stop the helper on the phone.
                if (setting(c, "adb_enabled") != 1) { Log.i(TAG, "USB debugging is off, leaving wireless debugging on"); return; }
                setting(c, 0);
                put(c, "turnedOn", false);
                Log.i(TAG, "turned wireless debugging off again");
            }
            return;
        }
        // Watching Wi-Fi reports the current network straight away, so set it up only on these, not on each check.
        if (!action.endsWith(".CHECK")) watchWifi(c);
        String here = network(c);
        if (action.endsWith(".TRUST")) {
            if (here != null && !known(c).contains(here)) {
                java.util.List<String> k = new java.util.ArrayList<>(known(c));
                k.add(0, here);
                put(c, "known", String.join("\n", k.subList(0, Math.min(k.size(), 8)))); // the last few networks
            }
            return;
        }
        if (running(c) || setting(c) == 1) return; // already running, or already on
        if (here == null || !known(c).contains(here)) return; // somewhere else: Android would ask about the network
        Thread.sleep(5000); // a busy phone can be slow to answer; ask once more before deciding it isn't running
        if (running(c) || setting(c) == 1) return;
        setting(c, 1);
        put(c, "turnedOn", true);
        Log.i(TAG, "turned wireless debugging on for the Mac (" + action.substring(action.lastIndexOf('.') + 1) + ")");
        Object alarms = call(c, "getSystemService", "alarm");
        Object off = broadcast(c, PKG + ".OFF", 0x4000000); // immutable
        long at = (Long) Class.forName("android.os.SystemClock").getMethod("elapsedRealtime").invoke(null) + 3 * 60 * 1000;
        alarms.getClass().getMethod("set", int.class, long.class, Class.forName("android.app.PendingIntent")).invoke(alarms, 3, at, off);
    }

    // The program on the phone writes the port it listens on here.
    boolean running(Context c) {
        try {
            File f = new File(c.getExternalFilesDir(null), "agent.port");
            int port = Integer.parseInt(new String(Files.readAllBytes(f.toPath())).trim());
            try (Socket s = new Socket()) { s.connect(new InetSocketAddress("127.0.0.1", port), 3000); }
            return true;
        } catch (Exception e) { return false; }
    }

    // Identifies the Wi-Fi network without location access: its router, DHCP server and domain. Null if not on Wi-Fi.
    String network(Context c) throws Exception {
        Object cm = call(c, "getSystemService", "connectivity");
        Object n = call(cm, "getActiveNetwork");
        if (n == null) return null;
        Class<?> net = Class.forName("android.net.Network");
        Object caps = cm.getClass().getMethod("getNetworkCapabilities", net).invoke(cm, n);
        if (caps == null || !(Boolean) caps.getClass().getMethod("hasTransport", int.class).invoke(caps, 1)) return null; // Wi-Fi
        Object lp = cm.getClass().getMethod("getLinkProperties", net).invoke(cm, n);
        if (lp == null) return null;
        String gateway = "";
        for (Object r : (java.util.List<?>) call(lp, "getRoutes"))
            if ((Boolean) call(r, "isDefaultRoute") && call(r, "getGateway") != null) gateway += call(r, "getGateway");
        return gateway + "|" + call(lp, "getDhcpServerAddress") + "|" + call(lp, "getDomains");
    }

    // Wakes this when Wi-Fi connects, even if nothing of this app is running. Lasts until the phone restarts.
    void watchWifi(Context c) throws Exception {
        Object cm = call(c, "getSystemService", "connectivity");
        Class<?> b = Class.forName("android.net.NetworkRequest$Builder");
        Object req = b.getConstructor().newInstance();
        b.getMethod("addTransportType", int.class).invoke(req, 1);
        Object request = b.getMethod("build").invoke(req);
        Object pi = broadcast(c, PKG + ".CHECK", 0x8000000 | 0x2000000); // update current, mutable (the system adds details)
        cm.getClass().getMethod("registerNetworkCallback", Class.forName("android.net.NetworkRequest"), Class.forName("android.app.PendingIntent"))
            .invoke(cm, request, pi);
    }

    Object broadcast(Context c, String action, int flags) throws Exception {
        Intent i = new Intent(action).setClassName(PKG, ME);
        return Class.forName("android.app.PendingIntent").getMethod("getBroadcast", Context.class, int.class, Intent.class, int.class)
            .invoke(null, c, 0, i, flags);
    }

    int setting(Context c) throws Exception { return setting(c, "adb_wifi_enabled"); }

    int setting(Context c, String name) throws Exception {
        return (Integer) Class.forName("android.provider.Settings$Global").getMethod("getInt", Class.forName("android.content.ContentResolver"), String.class, int.class)
            .invoke(null, c.getContentResolver(), name, 0);
    }

    void setting(Context c, int on) throws Exception {
        Class.forName("android.provider.Settings$Global").getMethod("putInt", Class.forName("android.content.ContentResolver"), String.class, int.class)
            .invoke(null, c.getContentResolver(), "adb_wifi_enabled", on);
    }

    java.util.List<String> known(Context c) throws Exception {
        String k = (String) prefs(c).getClass().getMethod("getString", String.class, String.class).invoke(prefs(c), "known", "");
        return k.isEmpty() ? java.util.Collections.emptyList() : java.util.Arrays.asList(k.split("\n"));
    }

    Object prefs(Context c) { return call(c, "getSharedPreferences", "restart", 0); }

    void put(Context c, String key, Object value) throws Exception {
        Object e = call(prefs(c), "edit");
        if (value instanceof Boolean) e.getClass().getMethod("putBoolean", String.class, boolean.class).invoke(e, key, value);
        else e.getClass().getMethod("putString", String.class, String.class).invoke(e, key, value);
        call(e, "commit");
    }

    // Calls a method by name, matching arguments loosely (int for Integer).
    static Object call(Object on, String name, Object... args) {
        for (Method m : on.getClass().getMethods()) {
            if (!m.getName().equals(name) || m.getParameterCount() != args.length) continue;
            try { return m.invoke(on, args); } catch (IllegalArgumentException e) { continue; } catch (Exception e) { throw new RuntimeException(e); }
        }
        throw new RuntimeException("no " + name);
    }
}
