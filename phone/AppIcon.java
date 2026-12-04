import java.io.OutputStream;
import java.lang.reflect.Constructor;
import java.lang.reflect.Field;

// Runs on the phone and writes one app's icon to stdout as a PNG:
//   CLASSPATH=icon.jar app_process / AppIcon <package>
// Uses reflection so that it builds without the Android SDK.
public class AppIcon {
    static Class<?> c(String name) throws Exception { return Class.forName(name); }

    public static void main(String[] args) throws Exception {
        int size = 256;
        c("android.os.Looper").getMethod("prepareMainLooper").invoke(null);
        Class<?> thread = c("android.app.ActivityThread");
        Constructor<?> make = thread.getDeclaredConstructor();
        make.setAccessible(true);
        Object current = make.newInstance();
        Field f = thread.getDeclaredField("sCurrentActivityThread");
        f.setAccessible(true);
        f.set(null, current);
        f = thread.getDeclaredField("mSystemThread");
        f.setAccessible(true);
        f.setBoolean(current, true);
        // Samsung phones read this while creating the context.
        Constructor<?> settings = c("android.app.ConfigurationController").getDeclaredConstructor(c("android.app.ActivityThreadInternal"));
        settings.setAccessible(true);
        f = thread.getDeclaredField("mConfigurationController");
        f.setAccessible(true);
        f.set(current, settings.newInstance(current));
        Object context = thread.getDeclaredMethod("getSystemContext").invoke(current);

        Object packages = c("android.content.Context").getMethod("getPackageManager").invoke(context);
        Object icon = c("android.content.pm.PackageManager").getMethod("getApplicationIcon", String.class).invoke(packages, args[0]);

        Class<?> bitmap = c("android.graphics.Bitmap"), config = c("android.graphics.Bitmap$Config");
        Class<?> canvas = c("android.graphics.Canvas"), drawable = c("android.graphics.drawable.Drawable");
        Object image = bitmap.getMethod("createBitmap", int.class, int.class, config)
            .invoke(null, size, size, config.getField("ARGB_8888").get(null));
        drawable.getMethod("setBounds", int.class, int.class, int.class, int.class).invoke(icon, 0, 0, size, size);
        drawable.getMethod("draw", canvas).invoke(icon, canvas.getConstructor(bitmap).newInstance(image));

        Class<?> format = c("android.graphics.Bitmap$CompressFormat");
        bitmap.getMethod("compress", format, int.class, OutputStream.class)
            .invoke(image, format.getField("PNG").get(null), 100, System.out);
        System.out.flush();
        System.exit(0);
    }
}
