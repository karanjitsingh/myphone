import java.io.BufferedReader;
import java.io.File;
import java.io.InputStreamReader;
import java.lang.reflect.Proxy;
import java.util.Arrays;

// Pastes images. Runs while My Phone is connected and ends when its input closes.
// Says "image" or "other" when something is copied on the phone. Never reads what was copied, only its type.
// Commands: "image <file>" copies a file from the folder below and pastes it; "paste" pastes what's already copied.
public class Clip {
    // The shell app can share files in this folder with whichever app they're pasted into.
    static final File folder = new File("/data/user_de/0/com.android.shell/files/bugreports");
    static Object clipboard;
    static Class<?> manager;

    public static void main(String[] args) throws Exception {
        Object context = Phone.context();
        manager = Phone.c("android.content.ClipboardManager");
        clipboard = Phone.c("android.content.Context").getMethod("getSystemService", String.class).invoke(context, "clipboard");
        Class<?> listener = Phone.c("android.content.ClipboardManager$OnPrimaryClipChangedListener");
        Object changed = Proxy.newProxyInstance(Clip.class.getClassLoader(), new Class<?>[] {listener}, (self, method, a) -> {
            if (method.getName().equals("onPrimaryClipChanged")) say(hasImage() ? "image" : "other");
            if (method.getName().equals("hashCode")) return 1;
            if (method.getName().equals("equals")) return self == a[0];
            return null;
        });
        manager.getMethod("addPrimaryClipChangedListener", listener).invoke(clipboard, changed);
        Thread commands = new Thread(Clip::read);
        commands.start();
        say("ready");
        Phone.c("android.os.Looper").getMethod("loop").invoke(null);
    }

    static void say(String s) {
        System.out.println(s);
        System.out.flush();
    }

    static boolean hasImage() {
        try {
            Object d = manager.getMethod("getPrimaryClipDescription").invoke(clipboard);
            return d != null && (Boolean) d.getClass().getMethod("hasMimeType", String.class).invoke(d, "image/*");
        } catch (Exception e) {
            return false;
        }
    }

    static void read() {
        try {
            BufferedReader in = new BufferedReader(new InputStreamReader(System.in));
            for (String line; (line = in.readLine()) != null; ) {
                try {
                    if (line.startsWith("image ")) copy(line.substring(6));
                    Runtime.getRuntime().exec(new String[] {"input", "keyevent", "279"}).waitFor(); // KEYCODE_PASTE
                    say("pasted");
                } catch (Exception e) {
                    Throwable t = e;
                    while (t.getCause() != null) t = t.getCause();
                    say("error " + t.toString().split("\n")[0]);
                }
            }
        } catch (Exception e) { }
        System.exit(0);
    }

    static void copy(String name) throws Exception {
        Class<?> uri = Phone.c("android.net.Uri"), item = Phone.c("android.content.ClipData$Item"), data = Phone.c("android.content.ClipData");
        String end = name.substring(name.lastIndexOf('.') + 1);
        String type = "image/" + (end.equals("jpg") ? "jpeg" : end);
        Object at = uri.getMethod("parse", String.class).invoke(null, "content://com.android.shell/bugreports/" + name);
        Object clip = data.getConstructor(CharSequence.class, String[].class, item)
            .newInstance("Image", new String[] {type}, item.getConstructor(uri).newInstance(at));
        manager.getMethod("setPrimaryClip", data).invoke(clipboard, clip);
        // Keep a few, in case an app is still reading one.
        File[] old = folder.listFiles((d, n) -> n.startsWith("myphone-"));
        if (old == null) return;
        Arrays.sort(old);
        for (int i = 0; i < old.length - 5; i++) old[i].delete();
    }
}
