import java.lang.reflect.Constructor;
import java.lang.reflect.Field;

// Sets up enough of Android for a plain program run over adb to use its services.
// Uses reflection so that it builds without the Android SDK.
class Phone {
    static Class<?> c(String name) throws Exception { return Class.forName(name); }

    static Object context() throws Exception {
        if (c("android.os.Looper").getMethod("myLooper").invoke(null) == null) c("android.os.Looper").getMethod("prepareMainLooper").invoke(null);
        Class<?> thread = c("android.app.ActivityThread");
        Constructor<?> make = thread.getDeclaredConstructor();
        make.setAccessible(true);
        Object current = make.newInstance();
        set(thread, null, "sCurrentActivityThread", current);
        set(thread, current, "mSystemThread", true);
        // Samsung phones read this while creating the context.
        Constructor<?> settings = c("android.app.ConfigurationController").getDeclaredConstructor(c("android.app.ActivityThreadInternal"));
        settings.setAccessible(true);
        set(thread, current, "mConfigurationController", settings.newInstance(current));
        Object context = thread.getDeclaredMethod("getSystemContext").invoke(current);
        // adb runs as the shell app, so say so; services check.
        Class<?> builder = c("android.content.AttributionSource$Builder");
        Object source = builder.getConstructor(int.class).newInstance(2000);
        builder.getMethod("setPackageName", String.class).invoke(source, "com.android.shell");
        set(c("android.app.ContextImpl"), context, "mAttributionSource", builder.getMethod("build").invoke(source));
        // Some services expect an app to be running.
        Object app = c("android.app.Application").getConstructor().newInstance();
        set(c("android.content.ContextWrapper"), app, "mBase", context);
        set(thread, current, "mInitialApplication", app);
        return context;
    }

    static void set(Class<?> type, Object on, String field, Object value) throws Exception {
        Field f = type.getDeclaredField(field);
        f.setAccessible(true);
        f.set(on, value);
    }
}
