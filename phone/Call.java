import java.io.BufferedReader;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.BufferedOutputStream;
import java.io.EOFException;
import java.io.InputStreamReader;
import java.lang.reflect.Method;

// Runs for the length of a phone call, so it can be answered and spoken on the Mac.
// Both ways, messages are: one letter, a two-byte length, then the content.
//   to the Mac:   S ringing | active | idle     A sound from the caller     T talking     E what went wrong     L notes for the log
//   from the Mac: C answer | end | talk | stop  A sound for the caller
// Sound is 16 kHz, 16-bit, mono. If the Mac goes away, the call goes back to the phone.
public class Call {
    static final int RATE = 16000, FRAME = RATE / 50 * 2; // 20 ms
    static final int MODE_NORMAL = 0, MODE_IN_COMMUNICATION = 3, MODE_CALL_REDIRECT = 5, MODE_COMMUNICATION_REDIRECT = 6;
    static final int REDIRECT_PSTN = 1, REDIRECT_VOIP = 2;
    static final int VOICE_DOWNLINK = 3, USAGE_CALL_ASSISTANT = 17, CONTENT_SPEECH = 1;

    static final DataOutputStream out = new DataOutputStream(new BufferedOutputStream(System.out));
    static Object context, audio;
    static volatile Object record, track;
    static volatile boolean talking;
    static boolean redirected;
    static volatile String state = "";
    static int loudest, sent;

    static synchronized void say(char type, byte[] data, int size) {
        try {
            out.writeByte(type);
            out.writeShort(size);
            out.write(data, 0, size);
            out.flush();
        } catch (Exception e) {
            quit();
        }
    }

    static void say(char type, String text) {
        byte[] b = text.getBytes();
        say(type, b, Math.min(b.length, 1000));
    }

    public static void main(String[] args) throws Exception {
        context = Phone.context();
        audio = Phone.c("android.content.Context").getMethod("getSystemService", String.class).invoke(context, "audio");
        Phone.set(audio.getClass(), audio, "mApplicationContext", context); // changing the mode needs it
        new Thread(Call::commands).start();
        int quiet = 0;
        boolean seen = false;
        while (true) {
            String now = callState();
            if (!now.equals("idle")) { seen = true; quiet = 0; }
            else if (++quiet > (seen ? 1 : 8)) { // the call's notification can come a little before the call
                say('S', "idle");
                quit();
            }
            if (!now.equals("idle") && !now.equals(state)) say('S', state = now);
            Thread.sleep(400);
        }
    }

    static void quit() {
        stop();
        System.exit(0);
    }

    // One line per SIM: 0 idle, 1 ringing, 2 in a call.
    static String callState() throws Exception {
        Process p = Runtime.getRuntime().exec(new String[] {"dumpsys", "telephony.registry"});
        BufferedReader r = new BufferedReader(new InputStreamReader(p.getInputStream()));
        int most = 0;
        for (String line; (line = r.readLine()) != null; ) {
            line = line.trim();
            if (line.matches("mCallState=[012]")) most = Math.max(most, line.charAt(11) - '0');
        }
        p.waitFor();
        if (most == 0) {
            // Calls from apps like WhatsApp don't show in the phone's call state, but put the sound in calling mode.
            int m = (Integer) audio.getClass().getMethod("getMode").invoke(audio);
            if (m == MODE_IN_COMMUNICATION || m == MODE_COMMUNICATION_REDIRECT) return "active";
        }
        return most == 2 ? "active" : most == 1 ? "ringing" : "idle";
    }

    static void commands() {
        try {
            DataInputStream in = new DataInputStream(System.in);
            byte[] b = new byte[65536];
            while (true) {
                int type = in.readByte(), size = in.readUnsignedShort();
                in.readFully(b, 0, size);
                if (type == 'A') { speak(b, size); continue; }
                String c = new String(b, 0, size);
                if (c.equals("answer") && state.equals("ringing")) key(5); // KEYCODE_CALL
                else if (c.equals("end") && !state.isEmpty()) key(6); // KEYCODE_ENDCALL
                else if (c.equals("talk")) talk();
                else if (c.equals("stop")) stop();
            }
        } catch (EOFException e) {
        } catch (Exception e) {
            say('E', cause(e));
        }
        quit();
    }

    static void key(int code) throws Exception {
        Runtime.getRuntime().exec(new String[] {"input", "keyevent", String.valueOf(code)}).waitFor();
    }

    static String cause(Throwable t) {
        while (t.getCause() != null) t = t.getCause();
        return t.toString().split("\n")[0];
    }

    static void mode(int m) throws Exception {
        audio.getClass().getMethod("setMode", int.class).invoke(audio, m);
    }

    static Object format(String mask) throws Exception {
        Class<?> k = Phone.c("android.media.AudioFormat"), b = Phone.c("android.media.AudioFormat$Builder");
        Object f = b.getConstructor().newInstance();
        b.getMethod("setEncoding", int.class).invoke(f, 2); // 16-bit
        b.getMethod("setSampleRate", int.class).invoke(f, RATE);
        b.getMethod("setChannelMask", int.class).invoke(f, k.getField(mask).getInt(null));
        return b.getMethod("build").invoke(f);
    }

    static Object open(String type, Object attributes, Object format, int buffer, int redirect) throws Exception {
        Class<?> b = Phone.c(type + "$Builder");
        Object o = b.getConstructor().newInstance();
        b.getMethod("setContext", Phone.c("android.content.Context")).invoke(o, context);
        b.getMethod("setAudioAttributes", Phone.c("android.media.AudioAttributes")).invoke(o, attributes);
        b.getMethod("setAudioFormat", Phone.c("android.media.AudioFormat")).invoke(o, format);
        b.getMethod("setBufferSizeInBytes", int.class).invoke(o, buffer);
        b.getMethod("setCallRedirectionMode", int.class).invoke(o, redirect);
        Object made = b.getMethod("build").invoke(o);
        if ((Integer) made.getClass().getMethod("getState").invoke(made) != 1) throw new IllegalStateException(type + " not ready");
        return made;
    }

    // Moves the call's sound from the phone's own microphone and speaker to the Mac.
    static synchronized void talk() {
        if (talking) return;
        try {
            // Wi-Fi calls are carried like internet calls: their sound passes through Android, so it can be taken from there.
            int m = (Integer) audio.getClass().getMethod("getMode").invoke(audio);
            int redirect = m == MODE_IN_COMMUNICATION || m == MODE_COMMUNICATION_REDIRECT ? REDIRECT_VOIP : REDIRECT_PSTN;
            say('L', (redirect == REDIRECT_VOIP ? "Wi-Fi" : "mobile") + " call, mode " + m);
            if (redirect == REDIRECT_PSTN) {
                redirected = true;
                mode(MODE_CALL_REDIRECT);
                Thread.sleep(150);
            }
            Class<?> ab = Phone.c("android.media.AudioAttributes$Builder");
            Object a = ab.getConstructor().newInstance();
            ab.getMethod("setInternalCapturePreset", int.class).invoke(a, VOICE_DOWNLINK);
            Object from = open("android.media.AudioRecord", ab.getMethod("build").invoke(a), format("CHANNEL_IN_MONO"), FRAME * 8, redirect);
            record = from;
            a = ab.getConstructor().newInstance();
            ab.getMethod("setSystemUsage", int.class).invoke(a, USAGE_CALL_ASSISTANT);
            ab.getMethod("setContentType", int.class).invoke(a, CONTENT_SPEECH);
            Object to = open("android.media.AudioTrack", ab.getMethod("build").invoke(a), format("CHANNEL_OUT_MONO"), FRAME * 8, redirect);
            track = to;
            from.getClass().getMethod("startRecording").invoke(from);
            to.getClass().getMethod("play").invoke(to);
            talking = true; mark(true);
            new Thread(() -> listen(from)).start();
            say('T', "");
        } catch (Exception e) {
            stop();
            say('E', cause(e));
        }
    }

    static void listen(Object from) {
        try {
            Method read = from.getClass().getMethod("read", byte[].class, int.class, int.class);
            byte[] b = new byte[FRAME];
            int frames = 0;
            while (talking && record == from) {
                int n = (Integer) read.invoke(from, b, 0, b.length);
                if (n < 0) throw new IllegalStateException("read " + n);
                if (n == 0) continue;
                for (int i = 0; i + 1 < n; i += 2) loudest = Math.max(loudest, Math.abs((short) (b[i] & 255 | b[i + 1] << 8)));
                say('A', b, n);
                if (++frames % 250 == 0) { // every five seconds, to tell silence from sound
                    say('L', "caller loudness " + loudest + ", sent " + sent + " bytes");
                    loudest = 0;
                    sent = 0;
                }
            }
        } catch (Exception e) {
            if (talking && record == from) { stop(); say('E', cause(e)); }
        }
    }

    // Doesn't wait when the phone is behind, so delay can't build up.
    static void speak(byte[] b, int size) {
        Object to = track;
        if (!talking || to == null) return;
        try {
            int n = (Integer) to.getClass().getMethod("write", byte[].class, int.class, int.class, int.class).invoke(to, b, 0, size, 1);
            if (n > 0) sent += n;
        } catch (Exception e) {
            if (talking && track == to) { stop(); say('E', cause(e)); }
        }
    }

    // Lets the My Phone app on the phone show where the call's sound is.
    static void mark(boolean onMac) {
        java.io.File f = new java.io.File("/data/local/tmp/myphone/call-on-mac");
        try { if (onMac) f.createNewFile(); else f.delete(); } catch (Exception e) { }
    }

    static synchronized void stop() {
        if (talking) mark(false);
        talking = false;
        Object r = record, t = track;
        record = null;
        track = null;
        try { if (r != null) r.getClass().getMethod("release").invoke(r); } catch (Exception e) { }
        try { if (t != null) t.getClass().getMethod("release").invoke(t); } catch (Exception e) { }
        if (!redirected) return;
        redirected = false;
        try { mode(MODE_NORMAL); } catch (Exception e) { } // only gives up our own claim; the call keeps its own
    }
}
