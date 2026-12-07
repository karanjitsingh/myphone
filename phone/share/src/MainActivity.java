package local.myphone.share;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;
import android.view.View;
import android.widget.LinearLayout;
import android.widget.TextView;
import java.io.BufferedReader;
import java.io.File;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.file.Files;

// The My Phone app on the phone: shows whether it's connected to the Mac, and lets you reset or reconnect.
// Built in code (no layout files), styled to sit alongside the phone's own settings.
public class MainActivity extends Activity {
    boolean dark;
    int ink, soft, card, page, accent = 0xFF3E82F7;
    View dot;
    TextView status, detail, reset, reconnect, resetNote, reconnectNote;
    LinearLayout soundRow, callRow;
    TextView soundPhone, soundMac, callPhone, callMac;
    TextView soundLabel, callLabel;
    // A move asked for here, shown at once and held until the phone confirms it (or 10 seconds pass): the regular
    // status checks would otherwise show the old place while the Mac is still moving the sound.
    String wantSound, wantCall;
    long wantSoundUntil, wantCallUntil;
    volatile boolean visible;

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        dark = (uiMode() & 0x30) == 0x20;
        ink = dark ? 0xFFF2F2F2 : 0xFF111111;
        soft = dark ? 0xFF9A9AA0 : 0xFF6B6B70;
        card = dark ? 0xFF1C1C1E : 0xFFFFFFFF;
        page = dark ? 0xFF000000 : 0xFFF2F2F7;
        try { // no old-style title bar, and the page colour under the status bar
            Object bar = getClass().getMethod("getActionBar").invoke(this);
            if (bar != null) bar.getClass().getMethod("hide").invoke(bar);
            Object w = getClass().getMethod("getWindow").invoke(this);
            w.getClass().getMethod("setStatusBarColor", int.class).invoke(w, page);
            w.getClass().getMethod("setNavigationBarColor", int.class).invoke(w, page);
            if (!dark) { // dark status bar icons on a light page
                Object v = w.getClass().getMethod("getDecorView").invoke(w);
                v.getClass().getMethod("setSystemUiVisibility", int.class).invoke(v, 0x2000 | 0x10);
            }
        } catch (Exception e) { }

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(dp(20), dp(56), dp(20), dp(24));
        background(root, page, 0);

        TextView title = text("My Phone", 34, ink, true);
        title.setPadding(dp(4), 0, 0, dp(20));
        root.addView(title);

        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(dp(20), dp(20), dp(20), dp(20));
        background(box, card, dp(24));
        LinearLayout head = new LinearLayout(this);
        dot = new View(this);
        background(dot, soft, dp(7));
        size(dot, dp(14), dp(14));
        head.addView(dot);
        status = text("Checking…", 20, ink, true);
        status.setPadding(dp(12), 0, 0, 0);
        head.addView(status);
        head.setGravity(0x10); // centre vertically
        box.addView(head);
        detail = text("", 15, soft, false);
        detail.setPadding(0, dp(10), 0, 0);
        box.addView(detail);
        // Where sound plays: chosen by itself (on the Mac while you use the phone there), or here.
        TextView[] two = new TextView[2];
        soundRow = choice("Sound plays on", two);
        soundPhone = two[0]; soundMac = two[1]; soundLabel = label;
        soundPhone.setOnClickListener(new View.OnClickListener() { public void onClick(View v) { move("sound", "phone"); } });
        soundMac.setOnClickListener(new View.OnClickListener() { public void onClick(View v) { move("sound", "mac"); } });
        box.addView(soundRow);
        callRow = choice("Call sound on", two);
        callPhone = two[0]; callMac = two[1]; callLabel = label;
        callPhone.setOnClickListener(new View.OnClickListener() { public void onClick(View v) { move("call", "phone"); } });
        callMac.setOnClickListener(new View.OnClickListener() { public void onClick(View v) { move("call", "mac"); } });
        box.addView(callRow);
        show(soundRow, false);
        show(callRow, false);
        root.addView(box);

        root.addView(space(dp(20)));
        TextView received = button("Received files", false);
        received.setOnClickListener(new View.OnClickListener() { public void onClick(View v) { openReceived(); } });
        root.addView(received);
        root.addView(note("What your Mac sent to this phone, in the “From Mac” folder."));
        reset = button("Reset", true);
        reset.setOnClickListener(new View.OnClickListener() { public void onClick(View v) { ask("reset"); } });
        root.addView(reset);
        resetNote = note("Gives this phone its sound back if it's stuck. Stops mirroring and call sound here; your Mac reconnects by itself.");
        root.addView(resetNote);
        reconnect = button("Reconnect", true);
        reconnect.setOnClickListener(new View.OnClickListener() { public void onClick(View v) { reconnect(); } });
        root.addView(reconnect);
        reconnectNote = note("Lets your Mac start My Phone again after this phone restarts. Works on Wi-Fi networks your Mac has used; otherwise plug into your Mac once.");
        root.addView(reconnectNote);
        setContentView(root);
    }

    @Override protected void onResume() {
        super.onResume();
        visible = true;
        new Thread() { // keep the status current while open
            public void run() {
                while (visible) {
                    runOnUiThread(new Runnable() { public void run() { ask("status"); } });
                    try { Thread.sleep(3000); } catch (Exception e) { }
                }
            }
        }.start();
    }

    @Override protected void onPause() {
        super.onPause();
        visible = false;
    }

    // Asks My Phone's helper on this phone, which listens only on the phone's own address and wants its secret.
    void ask(final String command) {
        if (command.equals("reset")) { reset.setEnabled(false); reset.setAlpha(0.5f); }
        new Thread() {
            public void run() {
                String answer = null;
                try {
                    String[] n = new String(Files.readAllBytes(new File(getExternalFilesDir(null), "agent.control").toPath())).split("\n");
                    try (Socket s = new Socket()) {
                        s.connect(new InetSocketAddress("127.0.0.1", Integer.parseInt(n[0].trim())), 1000);
                        s.setSoTimeout(15000);
                        OutputStream out = s.getOutputStream();
                        out.write((n[1].trim() + " " + command + "\n").getBytes());
                        out.flush();
                        answer = new BufferedReader(new InputStreamReader(s.getInputStream())).readLine();
                    }
                } catch (Exception e) { }
                final String a = answer;
                runOnUiThread(new Runnable() { public void run() { show(a, command.equals("reset")); } });
            }
        }.start();
    }

    String lastNote = "";

    void show(String answer, boolean afterReset) {
        reset.setEnabled(true);
        reset.setAlpha(1);
        boolean running = answer != null, connected = running && !answer.contains("connected=0"), mirroring = running && answer.contains("mirroring=1");
        boolean onMac = running && answer.contains("sound=mac");
        String c = !running || answer.contains("call=none") || !answer.contains("call=") ? "none" : answer.contains("call=mac") ? "mac" : "phone";
        long now = System.currentTimeMillis();
        if (wantSound != null && (now > wantSoundUntil || wantSound.equals(onMac ? "mac" : "phone") || !mirroring)) wantSound = null;
        if (wantCall != null && (now > wantCallUntil || wantCall.equals(c) || c.equals("none"))) wantCall = null;
        if (wantSound != null) onMac = wantSound.equals("mac");
        show(soundRow, connected && mirroring);
        pick(soundPhone, soundMac, onMac);
        soundLabel.setText(wantSound == null ? "Sound plays on" : wantSound.equals("mac") ? "Moving sound to your Mac…" : "Moving sound to this phone…");
        show(callRow, connected && !c.equals("none"));
        boolean callOnMac = wantCall != null ? wantCall.equals("mac") : c.equals("mac");
        pick(callPhone, callMac, callOnMac);
        callLabel.setText(wantCall == null ? "Call sound on" : wantCall.equals("mac") ? "Moving the call to your Mac…" : "Moving the call to this phone…");
        if (!running) {
            state(0xFFFF9F0A, "Not running", "My Phone's helper stopped, usually because this phone restarted.");
        } else if (connected) {
            state(0xFF30D158, "Connected to your Mac",
                mirroring ? (onMac ? "Your Mac is showing this phone, and its sound plays there." : "Your Mac is showing this phone. Its sound plays here.")
                    : "Notifications, calls and files go to your Mac.");
        } else {
            state(0xFF0A84FF, "Ready", "Waiting for your Mac. It connects when it's awake and on the same Wi-Fi.");
        }
        if (afterReset) lastNote = "Done. This phone has its sound back.";
        if (!lastNote.isEmpty() && running) detail.setText(lastNote + " " + detailText);
        show(reset, running);
        show(resetNote, running);
        show(reconnect, !running);
        show(reconnectNote, !running);
    }

    String detailText = "";

    void state(int colour, String title, String text) {
        background(dot, colour, dp(7));
        status.setText(title);
        detailText = text;
        detail.setText(text);
    }

    void reconnect() {
        reconnect.setEnabled(false);
        reconnect.setAlpha(0.5f);
        detail.setText("Asking your Mac to reconnect. This takes up to a minute.");
        Intent i = new Intent("local.myphone.share.CHECK").setClassName("local.myphone.share", "local.myphone.share.Restart");
        try { getClass().getMethod("sendBroadcast", Intent.class).invoke(this, i); } catch (Exception e) { }
        new Thread() {
            public void run() {
                try { Thread.sleep(45000); } catch (Exception e) { }
                runOnUiThread(new Runnable() { public void run() { reconnect.setEnabled(true); reconnect.setAlpha(1); } });
            }
        }.start();
    }

    // Moves sound or a call's sound, through the helper, which tells the Mac. Shows the choice at once.
    void move(String what, String where) {
        long until = System.currentTimeMillis() + 10000;
        if (what.equals("sound")) {
            if (where.equals(wantSound)) return; // already on its way
            wantSound = where; wantSoundUntil = until;
            pick(soundPhone, soundMac, where.equals("mac"));
            soundLabel.setText(where.equals("mac") ? "Moving sound to your Mac…" : "Moving sound to this phone…");
        } else {
            if (where.equals(wantCall)) return;
            wantCall = where; wantCallUntil = until;
            pick(callPhone, callMac, where.equals("mac"));
            callLabel.setText(where.equals("mac") ? "Moving the call to your Mac…" : "Moving the call to this phone…");
        }
        ask(what + " " + where);
    }

    // The folder in the phone's own file manager: Samsung's My Files where there is one, else Android's Files.
    void openReceived() {
        String path = "/storage/emulated/0/From Mac";
        new File(path).mkdirs();
        try {
            Intent i = new Intent("samsung.myfiles.intent.action.LAUNCH_MY_FILES");
            i.putExtra("samsung.myfiles.intent.extra.START_PATH", path);
            startActivity(i);
            return;
        } catch (Exception e) { }
        try {
            Intent i = new Intent("android.intent.action.VIEW");
            i.setDataAndType(android.net.Uri.parse("content://com.android.externalstorage.documents/document/primary%3AFrom%20Mac"), "vnd.android.document/directory");
            i.addFlags(1); // read access
            startActivity(i);
        } catch (Exception e) { detail.setText("Couldn't open the folder. It's “From Mac” in this phone's storage."); }
    }

    TextView label; // the last choice()'s label

    // A label and a two-part switch: Phone | Mac. The halves come back in two, the label in label.
    LinearLayout choice(String text, TextView[] two) {
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.VERTICAL);
        row.setPadding(0, dp(18), 0, 0);
        TextView l = text(text, 13, soft, false);
        label = l;
        l.setPadding(dp(2), 0, 0, dp(8));
        row.addView(l);
        LinearLayout pair = new LinearLayout(this);
        pair.setPadding(dp(3), dp(3), dp(3), dp(3));
        background(pair, dark ? 0xFF2C2C2E : 0xFFE9E9EE, dp(20));
        TextView phone = segment("Phone"), mac = segment("Mac");
        pair.addView(phone);
        pair.addView(mac);
        weight(phone);
        weight(mac);
        row.addView(pair);
        two[0] = phone;
        two[1] = mac;
        return row;
    }

    TextView segment(String label) {
        TextView t = text(label, 15, ink, true);
        t.setGravity(0x11);
        t.setPadding(0, dp(9), 0, dp(9));
        return t;
    }

    // The chosen half filled in.
    void pick(TextView phone, TextView mac, boolean onMac) {
        background(onMac ? phone : mac, 0x00000000, dp(17));
        background(onMac ? mac : phone, accent, dp(17));
        (onMac ? phone : mac).setTextColor(ink);
        (onMac ? mac : phone).setTextColor(0xFFFFFFFF);
    }

    // Shares the row's width equally.
    void weight(View v) {
        try {
            Class<?> p = Class.forName("android.widget.LinearLayout$LayoutParams");
            Object lp = p.getConstructor(int.class, int.class, float.class).newInstance(0, -2, 1f);
            View.class.getMethod("setLayoutParams", Class.forName("android.view.ViewGroup$LayoutParams")).invoke(v, lp);
        } catch (Exception e) { }
    }


    TextView text(String s, float size, int colour, boolean bold) {
        TextView t = new TextView(this);
        t.setText(s);
        t.setTextSize(size);
        t.setTextColor(colour);
        t.setLineSpacing(0, 1.15f);
        if (bold) typeface(t, "sans-serif-medium");
        return t;
    }

    TextView button(String label, boolean primary) {
        TextView b = text(label, 17, primary ? 0xFFFFFFFF : accent, true);
        b.setGravity(0x11); // centred
        b.setPadding(0, dp(15), 0, dp(15));
        background(b, primary ? accent : card, dp(28));
        return b;
    }

    TextView note(String s) {
        TextView t = text(s, 13, soft, false);
        t.setPadding(dp(8), dp(8), dp(8), dp(24));
        return t;
    }

    View space(int h) {
        View v = new View(this);
        size(v, -1, h);
        return v;
    }

    void show(View v, boolean on) { v.setVisibility(on ? View.VISIBLE : View.GONE); }

    int dp(int v) {
        try {
            Object res = getClass().getMethod("getResources").invoke(this);
            Object m = res.getClass().getMethod("getDisplayMetrics").invoke(res);
            return Math.round(v * m.getClass().getField("density").getFloat(m));
        } catch (Exception e) { return v * 3; }
    }

    int uiMode() {
        try {
            Object res = getClass().getMethod("getResources").invoke(this);
            Object c = res.getClass().getMethod("getConfiguration").invoke(res);
            return c.getClass().getField("uiMode").getInt(c);
        } catch (Exception e) { return 0; }
    }

    // Rounded, filled background.
    void background(View v, int colour, int radius) {
        try {
            Class<?> g = Class.forName("android.graphics.drawable.GradientDrawable");
            Object d = g.getConstructor().newInstance();
            g.getMethod("setColor", int.class).invoke(d, colour);
            g.getMethod("setCornerRadius", float.class).invoke(d, (float) radius);
            View.class.getMethod("setBackground", Class.forName("android.graphics.drawable.Drawable")).invoke(v, d);
        } catch (Exception e) { }
    }

    void size(View v, int w, int h) {
        try {
            Class<?> p = Class.forName("android.widget.LinearLayout$LayoutParams");
            Object lp = p.getConstructor(int.class, int.class).newInstance(w, h);
            View.class.getMethod("setLayoutParams", Class.forName("android.view.ViewGroup$LayoutParams")).invoke(v, lp);
        } catch (Exception e) { }
    }

    void typeface(TextView t, String family) {
        try {
            Class<?> tf = Class.forName("android.graphics.Typeface");
            Object f = tf.getMethod("create", String.class, int.class).invoke(null, family, 0);
            TextView.class.getMethod("setTypeface", tf).invoke(t, f);
        } catch (Exception e) { }
    }
}
