import java.io.OutputStream;

// Writes one app's icon to stdout as a PNG:
//   CLASSPATH=phone.jar app_process / AppIcon <package>
public class AppIcon {
    public static void main(String[] args) throws Exception {
        int size = 256;
        Object packages = Phone.c("android.content.Context").getMethod("getPackageManager").invoke(Phone.context());
        Object icon = Phone.c("android.content.pm.PackageManager").getMethod("getApplicationIcon", String.class).invoke(packages, args[0]);

        Class<?> bitmap = Phone.c("android.graphics.Bitmap"), config = Phone.c("android.graphics.Bitmap$Config");
        Class<?> canvas = Phone.c("android.graphics.Canvas"), drawable = Phone.c("android.graphics.drawable.Drawable");
        Object image = bitmap.getMethod("createBitmap", int.class, int.class, config)
            .invoke(null, size, size, config.getField("ARGB_8888").get(null));
        drawable.getMethod("setBounds", int.class, int.class, int.class, int.class).invoke(icon, 0, 0, size, size);
        drawable.getMethod("draw", canvas).invoke(icon, canvas.getConstructor(bitmap).newInstance(image));

        Class<?> format = Phone.c("android.graphics.Bitmap$CompressFormat");
        bitmap.getMethod("compress", format, int.class, OutputStream.class)
            .invoke(image, format.getField("PNG").get(null), 100, System.out);
        System.out.flush();
        System.exit(0);
    }
}
