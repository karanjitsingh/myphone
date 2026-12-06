import java.io.*;
import java.lang.reflect.Proxy;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.security.KeyStore;
import java.security.cert.CertificateFactory;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Semaphore;
import javax.net.ssl.*;

// Lets My Phone reach the phone without wireless debugging, so Android never asks whether to trust a network.
// Started over adb (usually the cable) and runs until the phone restarts. Listens on Wi-Fi, accepts only the Mac
// whose certificate it was given, and speaks adb's own protocol inside that encrypted link. The Mac's adb then
// treats it like any other connected phone.
// Usage: app_process / Agent <folder> <name to announce> <version>
public class Agent {
    static String dir, name;
    static boolean debug;
    static final int CNXN = 0x4e584e43, OPEN = 0x4e45504f, OKAY = 0x59414b4f, CLSE = 0x45534c43, WRTE = 0x45545257;
    static final int VERSION = 0x01000001, MAX = 256 * 1024;
    static final int WINDOW = 32 * 1024 * 1024; // with delayed acks: how much the Mac may send before hearing back, as adbd does

    static void log(String s) { System.out.println(new java.util.Date() + " " + s); System.out.flush(); }

    public static void main(String[] a) throws Exception {
        dir = a[0];
        name = a[1];
        debug = new File(dir + "/debug").exists();
        SSLContext tls = tls();
        final ServerSocket server = new ServerSocket(a.length > 3 ? Integer.parseInt(a[3]) : 0);
        log("listening on " + server.getLocalPort());
        // Tells the Send to Mac app it's running, so the app doesn't turn wireless debugging on after a restart for nothing.
        try {
            File note = new File("/sdcard/Android/data/local.myphone.share/files");
            note.mkdirs();
            try (FileOutputStream o = new FileOutputStream(new File(note, "agent.port"))) { o.write(String.valueOf(server.getLocalPort()).getBytes()); }
        } catch (Exception e) { log("can't leave a note for the app: " + cause(e)); }
        Thread accept = new Thread(() -> {
            while (true) {
                try {
                    Socket s = server.accept();
                    new Thread(() -> serve(tls, s)).start();
                } catch (Exception e) { log("accept: " + e); }
            }
        });
        accept.start();
        Object context = Phone.context();
        Agent.context = context;
        try { announce(context, server.getLocalPort()); } catch (Exception e) { log("can't announce: " + cause(e)); }
        new Thread(Agent::control).start();
        Phone.c("android.os.Looper").getMethod("loop").invoke(null);
    }

    static Object context;
    static final java.util.Set<Session> sessions = ConcurrentHashMap.newKeySet();

    // The My Phone app on this phone asks for status, or to reset. Apps may not connect to the debugging shell's Unix
    // sockets, so this listens on the phone's own address only. The secret is left in the app's private folder, which
    // other apps can't read, and the app must send it first.
    static void control() {
        try {
            ServerSocket server = new ServerSocket(0, 10, java.net.InetAddress.getByName("127.0.0.1"));
            byte[] r = new byte[16];
            new java.security.SecureRandom().nextBytes(r);
            StringBuilder secret = new StringBuilder();
            for (byte x : r) secret.append(String.format("%02x", x));
            File note = new File("/sdcard/Android/data/local.myphone.share/files/agent.control");
            try (FileOutputStream o = new FileOutputStream(note)) { o.write((server.getLocalPort() + "\n" + secret + "\n").getBytes()); }
            while (true) {
                try (Socket c = server.accept()) {
                    c.setSoTimeout(5000);
                    String line = new BufferedReader(new InputStreamReader(c.getInputStream())).readLine();
                    if (line == null || !line.startsWith(secret + " ")) continue;
                    String cmd = line.substring(secret.length() + 1);
                    if ("reset".equals(cmd)) reset();
                    // Moving the sound: done here at once where the phone can, and told to the Mac through the log,
                    // which it follows (the Mac starts its own sound, and moves a call's).
                    if ("sound phone".equals(cmd)) run("pkill -f '[c]om.genymobile.scrcpy.Server .*video=false'; log -t MyPhoneSound phone");
                    if ("sound mac".equals(cmd)) run("log -t MyPhoneSound mac");
                    if ("call phone".equals(cmd)) run("log -t MyPhoneSound callphone");
                    if ("call mac".equals(cmd)) run("log -t MyPhoneSound callmac");
                    if (cmd.startsWith("sound ") || cmd.startsWith("call ")) Thread.sleep(1500); // let the Mac act before answering
                    if ("status".equals(cmd)) {
                        recheck();
                        Thread.sleep(300); // a connection closed just now leaves the set
                    }
                    String servers = run("ps -A -o ARGS | grep '[c]om.genymobile.scrcpy.Server'"); // scrcpy says video=false for sound alone
                    boolean mirroring = false;
                    for (String l : servers.split("\n")) if (!l.isEmpty() && !l.contains("video=false")) mirroring = true;
                    boolean sound = servers.contains("video=false");
                    boolean call = !run("pgrep -f '^app_process / Call'").isEmpty();
                    boolean callOnMac = call && new File("/data/local/tmp/myphone/call-on-mac").exists();
                    c.getOutputStream().write(("connected=" + sessions.size() + " mirroring=" + (mirroring ? 1 : 0) + " sound=" + (sound ? "mac" : "phone")
                        + " call=" + (!call ? "none" : callOnMac ? "mac" : "phone") + "\n").getBytes());
                } catch (Exception e) { log("control: " + cause(e)); }
            }
        } catch (Exception e) { log("no control channel: " + cause(e)); }
    }

    // Gives the phone its sound back: stops mirroring and call sound, puts the audio mode back, and drops the Mac's
    // connections (it reconnects by itself).
    static void reset() {
        log("reset from the app");
        for (Session x : sessions) x.close();
        // Tell the Mac first, so it doesn't start the sound again once it sees its sound end.
        try { run("log -t MyPhoneSound phone; log -t MyPhoneSound callphone; sleep 0.5; pkill -f '[c]om.genymobile.scrcpy.Server'; pkill -f '^app_process / Call'"); } catch (Exception e) { }
        try {
            Object audio = Phone.c("android.content.Context").getMethod("getSystemService", String.class).invoke(context, "audio");
            Phone.set(audio.getClass(), audio, "mApplicationContext", context);
            audio.getClass().getMethod("setMode", int.class).invoke(audio, 0); // normal
        } catch (Exception e) { log("audio mode: " + cause(e)); }
    }

    static boolean same(File a, File b) {
        if (!b.isFile() || a.length() != b.length() || a.length() > 16 << 20) return false; // small files only (the scrcpy server)
        try { return java.util.Arrays.equals(java.nio.file.Files.readAllBytes(a.toPath()), java.nio.file.Files.readAllBytes(b.toPath())); }
        catch (Exception e) { return false; }
    }

    static String run(String cmd) throws Exception {
        Process p = new ProcessBuilder("sh", "-c", cmd).redirectErrorStream(true).start();
        String out = new String(p.getInputStream().readAllBytes(), StandardCharsets.UTF_8).trim();
        p.waitFor();
        return out;
    }

    static String cause(Throwable t) {
        while (t.getCause() != null) t = t.getCause();
        return t.toString();
    }

    static SSLContext tls() throws Exception {
        char[] pass = "myphone".toCharArray();
        KeyStore mine = KeyStore.getInstance("PKCS12");
        try (InputStream in = new FileInputStream(dir + "/phone.p12")) { mine.load(in, pass); }
        KeyManagerFactory km = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm());
        km.init(mine, pass);
        KeyStore mac = KeyStore.getInstance(KeyStore.getDefaultType());
        mac.load(null, null);
        try (InputStream in = new FileInputStream(dir + "/mac.pem")) {
            mac.setCertificateEntry("mac", CertificateFactory.getInstance("X.509").generateCertificate(in));
        }
        TrustManagerFactory tm = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm());
        tm.init(mac);
        SSLContext c = SSLContext.getInstance("TLS");
        c.init(km.getKeyManagers(), tm.getTrustManagers(), null);
        return c;
    }

    // So the Mac can find the phone on whatever Wi-Fi it's on.
    static void announce(Object context, int port) throws Exception {
        Class<?> info = Phone.c("android.net.nsd.NsdServiceInfo"), manager = Phone.c("android.net.nsd.NsdManager");
        Class<?> listener = Phone.c("android.net.nsd.NsdManager$RegistrationListener");
        Object i = info.getConstructor().newInstance();
        info.getMethod("setServiceName", String.class).invoke(i, name);
        info.getMethod("setServiceType", String.class).invoke(i, "_myphone._tcp");
        info.getMethod("setPort", int.class).invoke(i, port);
        // Network services check that the caller's package matches its user, so act as the shell app.
        Class<?> ctx = Phone.c("android.content.Context");
        context = ctx.getMethod("createPackageContext", String.class, int.class).invoke(context, "com.android.shell", 0);
        Object m = Phone.c("android.content.Context").getMethod("getSystemService", String.class).invoke(context, "servicediscovery");
        Object l = Proxy.newProxyInstance(Agent.class.getClassLoader(), new Class<?>[] {listener}, (self, method, args) -> {
            if (method.getName().equals("hashCode")) return 1;
            if (method.getName().equals("equals")) return self == args[0];
            if (method.getName().startsWith("on")) log("announce: " + method.getName());
            return null;
        });
        manager.getMethod("registerService", info, int.class, listener).invoke(m, i, 1, l);
    }

    // A minute without traffic starts checks; four missed ones (five minutes in all) end the connection.
    static void keepAlive(Socket s) {
        try {
            s.setKeepAlive(true);
            checks(s, 60, 60, 4);
            Object fd = Socket.class.getMethod("getFileDescriptor$").invoke(s);
            java.lang.reflect.Method set = Phone.c("android.system.Os").getMethod("setsockoptInt", FileDescriptor.class, int.class, int.class, int.class);
            // While sending (mirroring), give up if nothing is acknowledged for a minute, for instance when the Mac went to
            // sleep. Otherwise the phone could keep capturing its sound for a Mac that's gone, and stay silent.
            set.invoke(null, fd, 6, 18, 60000); // TCP_USER_TIMEOUT
        } catch (Exception e) { log("keepalive: " + cause(e)); }
    }

    // TCP keepalive: checks start after idle seconds without traffic, every interval seconds; count missed ones end it.
    static void checks(Socket s, int idle, int interval, int count) throws Exception {
        Object fd = Socket.class.getMethod("getFileDescriptor$").invoke(s);
        java.lang.reflect.Method set = Phone.c("android.system.Os").getMethod("setsockoptInt", FileDescriptor.class, int.class, int.class, int.class);
        set.invoke(null, fd, 6, 4, idle); // TCP_KEEPIDLE
        set.invoke(null, fd, 6, 5, interval); // TCP_KEEPINTVL
        set.invoke(null, fd, 6, 6, count); // TCP_KEEPCNT
    }

    // The app is open and showing the status, so find out soon whether each connection still works, rather than
    // in the five minutes keepalive takes: at once if this phone has left the network, else within a few seconds.
    static void recheck() {
        for (final Session x : sessions) {
            try {
                if (java.net.NetworkInterface.getByInetAddress(x.plain.getLocalAddress()) == null) { log("network gone, closing"); x.close(); continue; }
                if (System.currentTimeMillis() - x.lastIn < 5000 || x.checking) continue;
                x.checking = true;
                checks(x.plain, 2, 2, 2);
                new Thread() { // back to the usual checks once the app has stopped asking
                    public void run() {
                        try { Thread.sleep(30000); x.checking = false; checks(x.plain, 60, 60, 4); } catch (Exception e) { }
                    }
                }.start();
            } catch (Exception e) { log("recheck: " + cause(e)); }
        }
    }

    static void serve(SSLContext tls, Socket plain) {
        String from = plain.getInetAddress().getHostAddress();
        try {
            keepAlive(plain);
            plain.setTcpNoDelay(true);
            SSLSocket s = (SSLSocket) tls.getSocketFactory().createSocket(plain, null, plain.getPort(), true);
            s.setUseClientMode(false);
            s.setNeedClientAuth(true);
            s.startHandshake();
            log("connected from " + from);
            Session x = new Session(s);
            x.plain = plain;
            x.run();
        } catch (Exception e) {
            log("connection from " + from + " ended: " + cause(e));
        }
        try { plain.close(); } catch (Exception e) { }
    }

    // One connection from the Mac's adb, carrying many streams.
    static class Session {
        final DataInputStream in;
        final OutputStream out;
        final Map<Integer, Stream> streams = new ConcurrentHashMap<>();
        int next = 1, max = MAX;
        // adb's "delayed ack": instead of waiting for an OKAY after every packet, each side may send up to a window of bytes
        // and is told as they're used. Without it, every packet waits a full Wi-Fi round trip, which limits the video.
        boolean delayed;

        final Socket socket;
        Socket plain; // under the encryption, for keepalive and its address
        volatile long lastIn = System.currentTimeMillis();
        volatile boolean checking;

        Session(Socket s) throws IOException {
            socket = s;
            in = new DataInputStream(new BufferedInputStream(s.getInputStream(), 65536));
            out = new BufferedOutputStream(s.getOutputStream(), 65536);
        }

        synchronized void send(int cmd, int a0, int a1, byte[] data, int off, int len) throws IOException {
            ByteBuffer h = ByteBuffer.allocate(24).order(ByteOrder.LITTLE_ENDIAN);
            h.putInt(cmd).putInt(a0).putInt(a1).putInt(len).putInt(0).putInt(~cmd);
            out.write(h.array());
            if (len > 0) out.write(data, off, len);
            out.flush();
        }

        void send(int cmd, int a0, int a1) throws IOException { send(cmd, a0, a1, null, 0, 0); }

        // OKAY carries the number of bytes used when delayed acks are on.
        void ready(int id, int remote, int bytes) throws IOException {
            if (!delayed) { send(OKAY, id, remote); return; }
            byte[] b = ByteBuffer.allocate(4).order(ByteOrder.LITTLE_ENDIAN).putInt(bytes).array();
            send(OKAY, id, remote, b, 0, 4);
        }

        void close() { try { socket.close(); } catch (Exception e) { } }

        void run() throws Exception {
            byte[] h = new byte[24];
            sessions.add(this);
            try {
                while (true) {
                    in.readFully(h);
                    lastIn = System.currentTimeMillis();
                    ByteBuffer b = ByteBuffer.wrap(h).order(ByteOrder.LITTLE_ENDIAN);
                    int cmd = b.getInt(), a0 = b.getInt(), a1 = b.getInt(), len = b.getInt();
                    if (debug && cmd != WRTE) log("in " + new String(h, 0, 4, StandardCharsets.US_ASCII) + " " + a0 + " " + a1 + " " + len);
                    if (len < 0 || len > 1 << 20) throw new IOException("bad length");
                    byte[] data = new byte[len];
                    in.readFully(data);
                    if (cmd == CNXN) {
                        max = Math.min(MAX, a1);
                        delayed = new String(data, StandardCharsets.UTF_8).contains("delayed_ack");
                        byte[] banner = banner();
                        send(CNXN, VERSION, MAX, banner, 0, banner.length);
                    } else if (cmd == OPEN) {
                        // Opened on its own thread: connecting (to scrcpy's socket, say) can block, and this thread
                        // carries every stream of the connection. adb sends nothing to a stream before its OKAY.
                        final String service = new String(data, StandardCharsets.UTF_8).replace("\0", "");
                        final int id = next++, remote = a0, window = a1;
                        new Thread(() -> {
                            Stream st = Stream.make(this, id, remote, service);
                            try {
                                if (st == null) send(CLSE, 0, remote);
                                else {
                                    if (delayed) st.window(window); // what the Mac will accept before acknowledging
                                    streams.put(st.id, st);
                                    ready(st.id, remote, WINDOW);
                                    st.start();
                                }
                            } catch (Exception e) { log("open " + service.split("[:,]")[0] + ": " + cause(e)); if (st != null) st.close(); }
                        }, "open").start();
                    } else if (cmd == OKAY) {
                        Stream st = streams.get(a1);
                        if (st != null) {
                            if (delayed && len == 4) st.acked(ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN).getInt());
                            else st.ready.release();
                        }
                    } else if (cmd == WRTE) {
                        Stream st = streams.get(a1);
                        if (st != null) {
                            st.received(data);
                            ready(a1, a0, data.length);
                        }
                    } else if (cmd == CLSE) {
                        Stream st = streams.get(a1);
                        if (st != null) st.close();
                    }
                }
            } finally {
                sessions.remove(this);
                for (Stream st : streams.values()) st.close();
            }
        }

        byte[] banner() {
            String p = "";
            for (String k : new String[] {"ro.product.name", "ro.product.model", "ro.product.device"})
                p += k + "=" + prop(k) + ";";
            return ("device::" + p + "features=" + (delayed ? "delayed_ack" : "")).getBytes(StandardCharsets.UTF_8);
        }
    }

    static String prop(String k) {
        try {
            return (String) Phone.c("android.os.SystemProperties").getMethod("get", String.class).invoke(null, k);
        } catch (Exception e) { return ""; }
    }

    // One adb stream: a shell command, file transfer or socket.
    abstract static class Stream {
        final Session session;
        final int id, remote;
        final Semaphore ready = new Semaphore(1); // adb sends one packet at a time, then waits for OKAY
        volatile boolean closed;
        private long window = -1; // bytes the Mac will still accept, with delayed acks; -1 without them

        synchronized void window(int bytes) { window = bytes; }

        synchronized void acked(int bytes) {
            window += bytes;
            notifyAll();
        }

        Stream(Session s, int id, int remote) { session = s; this.id = id; this.remote = remote; }

        static Stream make(Session s, int id, int remote, String service) {
            try {
                if (service.equals("shell:getevent -lq")) return new Touches(s, id, remote);
                if (service.startsWith("shell:")) return new Command(s, id, remote, service.substring(6), true);
                if (service.startsWith("exec:")) return new Command(s, id, remote, service.substring(5), false);
                if (service.equals("sync:")) return new Sync(s, id, remote);
                if (service.startsWith("localabstract:")) return new Local(s, id, remote, service.substring(14));
                if (service.startsWith("tcp:")) return new Tcp(s, id, remote, Integer.parseInt(service.substring(4)));
            } catch (Exception e) {
                log("can't open " + service.split(":")[0] + ": " + cause(e));
                return null;
            }
            log("not supported: " + service.split("[:,]")[0]);
            return null;
        }

        abstract void start() throws Exception;
        abstract void received(byte[] data) throws Exception;
        void ended() { }

        void write(byte[] b, int off, int len) throws Exception {
            while (len > 0 && !closed) {
                int n = Math.min(len, session.max);
                if (window < 0) {
                    ready.acquire();
                } else {
                    synchronized (this) {
                        while (window <= 0 && !closed) wait();
                        window -= n;
                    }
                }
                if (closed) return;
                session.send(WRTE, id, remote, b, off, n);
                if (debug) log("out WRTE " + id + " " + n);
                off += n;
                len -= n;
            }
        }

        // Copies from the phone side until it ends, then closes.
        void pump(InputStream from) {
            new Thread(() -> {
                byte[] b = new byte[256 * 1024];
                try { for (int n; (n = from.read(b)) > 0; ) write(b, 0, n); } catch (Exception e) { }
                close();
            }).start();
        }

        void close() {
            synchronized (this) {
                if (closed) return;
                closed = true;
            }
            ready.release();
            synchronized (this) { notifyAll(); }
            session.streams.remove(id);
            ended();
            try { session.send(CLSE, id, remote); } catch (Exception e) { }
        }
    }

    // shell: and exec:, without a terminal.
    static class Command extends Stream {
        final String command;
        final boolean errors;
        Process p;
        int pid;

        Command(Session s, int id, int remote, String command, boolean errors) {
            super(s, id, remote);
            this.command = command.isEmpty() ? "sh" : command;
            this.errors = errors;
        }

        void start() throws Exception {
            // Its own process group, so closing the stream ends everything it started.
            ProcessBuilder b = new ProcessBuilder("setsid", "sh", "-c", command);
            if (errors) b.redirectErrorStream(true);
            else b.redirectError(new File("/dev/null"));
            p = b.start();
            try {
                java.lang.reflect.Field f = p.getClass().getDeclaredField("pid");
                f.setAccessible(true);
                pid = f.getInt(p);
            } catch (Exception e) { }
            pump(p.getInputStream());
        }

        void received(byte[] data) throws Exception {
            OutputStream o = p.getOutputStream();
            o.write(data);
            o.flush();
        }

        void ended() {
            if (pid > 0) {
                try { Runtime.getRuntime().exec(new String[] {"kill", "-9", "-" + pid}); } catch (Exception e) { }
            }
            p.destroy();
        }
    }

    // My Phone watches for touches with "getevent -lq", which only prints promptly to a terminal.
    // Reading the input devices here gives the lines it looks for straight away.
    static class Touches extends Stream {
        volatile boolean on = true;

        Touches(Session s, int id, int remote) { super(s, id, remote); }

        void start() {
            File[] devices = new File("/dev/input").listFiles((d, n) -> n.startsWith("event"));
            if (devices == null) { close(); return; }
            for (File d : devices) {
                new Thread(() -> {
                    try (FileInputStream in = new FileInputStream(d)) {
                        byte[] e = new byte[24]; // struct input_event on 64-bit
                        while (on && in.read(e) == 24) {
                            ByteBuffer b = ByteBuffer.wrap(e).order(ByteOrder.LITTLE_ENDIAN);
                            int type = b.getShort(16), code = b.getShort(18) & 0xffff, value = b.getInt(20);
                            if (type != 1 || value != 1) continue; // only key and button presses
                            String key = code == 0x14a ? "BTN_TOUCH" : code == 116 ? "KEY_POWER" : null;
                            if (key == null) continue;
                            byte[] line = (d.getPath() + ": EV_KEY       " + key + "            DOWN\n").getBytes();
                            synchronized (this) { write(line, 0, line.length); }
                        }
                    } catch (Exception e) { }
                }).start();
            }
        }

        void received(byte[] data) { }
        void ended() { on = false; }
    }

    // Unix sockets on the phone, such as scrcpy's.
    static class Local extends Stream {
        final Object socket;
        final OutputStream to;

        Local(Session s, int id, int remote, String name) throws Exception {
            super(s, id, remote);
            Class<?> ls = Phone.c("android.net.LocalSocket"), la = Phone.c("android.net.LocalSocketAddress");
            socket = ls.getConstructor().newInstance();
            ls.getMethod("connect", la).invoke(socket, la.getConstructor(String.class).newInstance(name));
            to = (OutputStream) ls.getMethod("getOutputStream").invoke(socket);
        }

        void start() throws Exception { pump((InputStream) socket.getClass().getMethod("getInputStream").invoke(socket)); }
        void received(byte[] data) throws Exception { to.write(data); to.flush(); }
        void ended() { try { socket.getClass().getMethod("close").invoke(socket); } catch (Exception e) { } }
    }

    static class Tcp extends Stream {
        final Socket socket;

        Tcp(Session s, int id, int remote, int port) throws Exception {
            super(s, id, remote);
            socket = new Socket("127.0.0.1", port);
        }

        void start() throws Exception { pump(socket.getInputStream()); }
        void received(byte[] data) throws Exception { socket.getOutputStream().write(data); }
        void ended() { try { socket.close(); } catch (Exception e) { } }
    }

    // adb push and pull: requests of a 4-letter id and a length, then data.
    static class Sync extends Stream {
        final PipedOutputStream feed = new PipedOutputStream();
        final DataInputStream req;
        final ByteArrayOutputStream reply = new ByteArrayOutputStream();

        Sync(Session s, int id, int remote) throws IOException {
            super(s, id, remote);
            req = new DataInputStream(new PipedInputStream(feed, 1 << 20));
        }

        void start() {
            new Thread(() -> {
                try { while (!closed && request()) { } } catch (Exception e) { log("sync: " + cause(e)); }
                close();
            }).start();
        }

        void received(byte[] data) throws Exception { feed.write(data); feed.flush(); }
        void ended() { try { feed.close(); } catch (Exception e) { } }

        int le() throws IOException { return Integer.reverseBytes(req.readInt()); }

        String id4() throws IOException {
            byte[] b = new byte[4];
            req.readFully(b);
            return new String(b, StandardCharsets.US_ASCII);
        }

        String text(int len) throws IOException {
            byte[] b = new byte[len];
            req.readFully(b);
            return new String(b, StandardCharsets.UTF_8);
        }

        void put(String id, int... values) {
            reply.write(id.getBytes(StandardCharsets.US_ASCII), 0, 4);
            for (int v : values) for (int i = 0; i < 4; i++) reply.write(v >> (8 * i));
        }

        void flush() throws Exception {
            byte[] b = reply.toByteArray();
            reply.reset();
            write(b, 0, b.length);
        }

        void fail(String message) throws Exception {
            byte[] m = message.getBytes(StandardCharsets.UTF_8);
            put("FAIL", m.length);
            reply.write(m, 0, m.length);
            flush();
        }

        int[] stat(String path) {
            try {
                Object st = Phone.c("android.system.Os").getMethod("lstat", String.class).invoke(null, path);
                Class<?> c = st.getClass();
                return new int[] {c.getField("st_mode").getInt(st), (int) c.getField("st_size").getLong(st), (int) c.getField("st_mtime").getLong(st)};
            } catch (Exception e) { return new int[] {0, 0, 0}; }
        }

        boolean request() throws Exception {
            String id = id4();
            int len = le();
            if (id.equals("QUIT")) return false;
            String path = text(len);
            if (id.equals("STAT")) {
                int[] s = stat(path);
                put("STAT", s[0], s[1], s[2]);
                flush();
            } else if (id.equals("LIST")) {
                String[] names = new File(path).list();
                if (names != null) for (String n : names) {
                    int[] s = stat(path + "/" + n);
                    byte[] nb = n.getBytes(StandardCharsets.UTF_8);
                    put("DENT", s[0], s[1], s[2], nb.length);
                    reply.write(nb, 0, nb.length);
                }
                put("DONE", 0, 0, 0, 0);
                flush();
            } else if (id.equals("SEND")) {
                int comma = path.lastIndexOf(',');
                File f = new File(comma < 0 ? path : path.substring(0, comma));
                f.getParentFile().mkdirs();
                // Written beside it, then renamed over it: a program still running from the old file (another scrcpy's
                // server) keeps reading the old one instead of crashing when it changes underneath.
                File temp = new File(f.getParentFile(), "." + f.getName() + ".part" + System.nanoTime());
                String error = null;
                OutputStream o = null;
                try { o = new FileOutputStream(temp); } catch (Exception e) { error = cause(e); }
                byte[] buf = new byte[65536];
                while (true) {
                    String part = id4();
                    int n = le();
                    if (part.equals("DONE")) {
                        if (o != null) {
                            o.close();
                            if (same(temp, f)) temp.delete(); // already there: leave it untouched for whoever is loading it
                            else {
                                temp.setLastModified(n * 1000L);
                                if (!temp.renameTo(f)) { temp.delete(); error = "can't write " + f; }
                            }
                        }
                        break;
                    }
                    if (!part.equals("DATA")) throw new IOException("unexpected " + part);
                    while (n > 0) {
                        int k = req.read(buf, 0, Math.min(n, buf.length));
                        if (k < 0) throw new EOFException();
                        if (o != null) o.write(buf, 0, k);
                        n -= k;
                    }
                }
                if (error != null) { temp.delete(); fail(error); }
                else { put("OKAY", 0); flush(); }
            } else if (id.equals("RECV")) {
                try (InputStream i = new FileInputStream(path)) {
                    byte[] buf = new byte[64 * 1024];
                    for (int n; (n = i.read(buf)) > 0; ) {
                        put("DATA", n);
                        reply.write(buf, 0, n);
                        flush();
                    }
                    put("DONE", 0);
                    flush();
                } catch (FileNotFoundException e) { fail(cause(e)); }
            } else {
                fail("not supported: " + id);
                return false;
            }
            return true;
        }
    }
}
