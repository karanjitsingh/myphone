package local.myphone.share;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;
import java.io.BufferedReader;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;

// The My Phone app on the phone: shows whether it's connected to the Mac, and lets you reset or reconnect.
public class MainActivity extends Activity {
    TextView status, detail;
    Button reset, reconnect;

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        LinearLayout page = new LinearLayout(this);
        page.setOrientation(LinearLayout.VERTICAL);
        int pad = px(28);
        page.setPadding(pad, px(72), pad, pad);
        TextView title = new TextView(this);
        title.setText("My Phone");
        title.setTextSize(32);
        status = new TextView(this);
        status.setTextSize(20);
        status.setPadding(0, px(24), 0, px(8));
        detail = new TextView(this);
        detail.setTextSize(15);
        detail.setPadding(0, 0, 0, px(28));
        reset = new Button(this);
        reset.setText("Reset");
        reset.setOnClickListener(new View.OnClickListener() { public void onClick(View v) { ask("reset"); } });
        TextView resetNote = new TextView(this);
        resetNote.setText("Stops mirroring and call sound on this phone and gives it its sound back. Your Mac reconnects by itself.");
        resetNote.setTextSize(13);
        resetNote.setPadding(0, px(6), 0, px(24));
        reconnect = new Button(this);
        reconnect.setText("Reconnect");
        reconnect.setOnClickListener(new View.OnClickListener() { public void onClick(View v) { reconnect(); } });
        page.addView(title);
        page.addView(status);
        page.addView(detail);
        page.addView(reset);
        page.addView(resetNote);
        page.addView(reconnect);
        setContentView(page);
    }

    @Override protected void onResume() {
        super.onResume();
        ask("status");
    }

    int px(int dp) {
        float d = 3;
        try {
            Object res = getClass().getMethod("getResources").invoke(this);
            Object metrics = res.getClass().getMethod("getDisplayMetrics").invoke(res);
            d = metrics.getClass().getField("density").getFloat(metrics);
        } catch (Exception e) { }
        return Math.round(dp * d);
    }

    // Asks My Phone's program on this phone. It only answers this app.
    void ask(final String command) {
        reset.setEnabled(false);
        new Thread() {
            public void run() {
                String answer = null;
                try {
                    // Where the helper listens and its secret, left in this app's own folder.
                    String[] note = new String(java.nio.file.Files.readAllBytes(new java.io.File(getExternalFilesDir(null), "agent.control").toPath())).split("\n");
                    try (java.net.Socket s = new java.net.Socket()) {
                        s.connect(new java.net.InetSocketAddress("127.0.0.1", Integer.parseInt(note[0].trim())), 1000);
                        s.setSoTimeout(15000);
                        OutputStream out = s.getOutputStream();
                        out.write((note[1].trim() + " " + command + "\n").getBytes());
                        out.flush();
                        answer = new BufferedReader(new InputStreamReader(s.getInputStream())).readLine();
                    }
                } catch (Exception e) { }
                final String a = answer;
                runOnUiThread(new Runnable() { public void run() { show(a, command.equals("reset")); } });
            }
        }.start();
    }

    void show(String answer, boolean afterReset) {
        if (answer == null) {
            status.setText("Not running");
            detail.setText("My Phone's helper isn't running on this phone, usually because the phone restarted. Plug it into your Mac once, or tap Reconnect while on a Wi-Fi network your Mac has used.");
            reset.setEnabled(false);
            reconnect.setEnabled(true);
            return;
        }
        boolean connected = !answer.contains("connected=0"), mirroring = answer.contains("mirroring=1");
        status.setText(connected ? "Connected to your Mac" : "Ready");
        String d = connected ? (mirroring ? "Your Mac is showing this phone, so its sound plays on the Mac." : "Notifications, calls and files go to your Mac.")
                             : "Waiting for your Mac. It connects when it's awake and on the same Wi-Fi.";
        if (afterReset) d = "Reset. This phone has its sound back. " + d;
        detail.setText(d);
        reset.setEnabled(true);
        reconnect.setEnabled(false);
    }

    // Turns wireless debugging on for a few minutes, on a network the Mac has used, so the Mac can start the helper again.
    void reconnect() {
        reconnect.setEnabled(false);
        detail.setText("Asking your Mac to reconnect…");
        Intent i = new Intent("local.myphone.share.CHECK").setClassName("local.myphone.share", "local.myphone.share.Restart");
        try { getClass().getMethod("sendBroadcast", Intent.class).invoke(this, i); } catch (Exception e) { }
        new Thread() { public void run() { try { Thread.sleep(20000); } catch (Exception e) { } runOnUiThread(new Runnable() { public void run() { ask("status"); } }); } }.start();
    }
}
