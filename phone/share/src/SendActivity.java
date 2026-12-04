package local.myphone.share;

import android.app.Activity;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.os.Bundle;
import android.util.Log;
import android.widget.Toast;
import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.List;

// "Send to Mac" in the Share menu. Leaves what was shared in this app's outbox, where My Phone picks it up over adb.
public class SendActivity extends Activity {
    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        if (state != null) { finish(); return; } // recreated, already sent
        final Intent in = getIntent();
        final List<Uri> files = new ArrayList<Uri>();
        if (Intent.ACTION_SEND_MULTIPLE.equals(in.getAction())) {
            ArrayList<Uri> all = in.getParcelableArrayListExtra(Intent.EXTRA_STREAM);
            if (all != null) files.addAll(all);
        } else {
            Uri one = (Uri) in.getParcelableExtra(Intent.EXTRA_STREAM);
            if (one != null) files.add(one);
        }
        final CharSequence text = in.getCharSequenceExtra(Intent.EXTRA_TEXT);
        // The files stay readable only while this is open, so it closes after copying them.
        new Thread() {
            public void run() {
                final boolean ok = save(files, text);
                runOnUiThread(new Runnable() {
                    public void run() {
                        Toast.makeText(SendActivity.this, ok ? "Sending to your Mac" : "Couldn't send this to your Mac", Toast.LENGTH_SHORT).show();
                        finish();
                    }
                });
            }
        }.start();
    }

    private boolean save(List<Uri> files, CharSequence text) {
        File box = getExternalFilesDir("outbox");
        String id = String.valueOf(System.currentTimeMillis());
        File part = new File(box, "." + id);
        try {
            if (!part.mkdirs()) return false;
            int n = 0;
            for (Uri u : files) {
                if (u == null || !"content".equals(u.getScheme())) continue; // never another app's idea of a file path
                copy(getContentResolver().openInputStream(u), new File(part, name(u, ++n)));
            }
            if (n == 0) {
                if (text == null || text.length() == 0) return false;
                OutputStream out = new FileOutputStream(new File(part, "shared.myphonetext"));
                out.write(text.toString().getBytes("UTF-8"));
                out.close();
            }
            return part.renameTo(new File(box, id)); // My Phone collects it when this screen closes
        } catch (Exception e) {
            Log.w("MyPhoneShare", "failed: " + e.getClass().getName());
            File[] left = part.listFiles();
            if (left != null) for (File f : left) f.delete();
            part.delete();
            return false;
        }
    }

    private String name(Uri u, int n) {
        String name = null;
        Cursor c = getContentResolver().query(u, new String[] {"_display_name"}, null, null, null);
        if (c != null) {
            if (c.moveToFirst()) name = c.getString(0);
            c.close();
        }
        if (name == null || name.length() == 0) name = "File";
        name = name.replaceAll("[/\\\\\\p{Cntrl}:]", "_").replaceAll("^\\.+", "");
        if (name.length() > 120) name = name.substring(name.length() - 120);
        return n == 1 ? name : n + " " + name; // two can share a name
    }

    private void copy(InputStream in, File to) throws Exception {
        OutputStream out = new FileOutputStream(to);
        byte[] b = new byte[1 << 16];
        for (int k; (k = in.read(b)) > 0; ) out.write(b, 0, k);
        out.close();
        in.close();
    }
}
