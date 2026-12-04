import java.io.*;
import java.nio.*;
import java.nio.file.*;
import java.security.*;
import java.security.cert.Certificate;
import java.util.*;

// Signs an APK the way current Android versions require (signature scheme v2).
// Usage: java Sign.java keystore password alias in.apk out.apk
public class Sign {
    static final int RSA_SHA256 = 0x0103;

    static byte[] join(byte[]... parts) {
        ByteArrayOutputStream o = new ByteArrayOutputStream();
        for (byte[] p : parts) o.writeBytes(p);
        return o.toByteArray();
    }
    static byte[] u32(int v) { return ByteBuffer.allocate(4).order(ByteOrder.LITTLE_ENDIAN).putInt(v).array(); }
    static byte[] u64(long v) { return ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN).putLong(v).array(); }
    static byte[] sized(byte[]... parts) { byte[] b = join(parts); return join(u32(b.length), b); }

    static byte[] digest(byte[]... sections) throws Exception {
        MessageDigest sha = MessageDigest.getInstance("SHA-256");
        ByteArrayOutputStream all = new ByteArrayOutputStream();
        int count = 0;
        for (byte[] s : sections)
            for (int at = 0; at < s.length; at += 1 << 20) {
                int n = Math.min(1 << 20, s.length - at);
                sha.update((byte) 0xa5);
                sha.update(u32(n));
                sha.update(s, at, n);
                all.writeBytes(sha.digest());
                count++;
            }
        return sha.digest(join(new byte[] {0x5a}, u32(count), all.toByteArray()));
    }

    public static void main(String[] a) throws Exception {
        KeyStore keys = KeyStore.getInstance(new File(a[0]), a[1].toCharArray());
        PrivateKey key = (PrivateKey) keys.getKey(a[2], a[1].toCharArray());
        Certificate cert = keys.getCertificate(a[2]);
        byte[] apk = Files.readAllBytes(Paths.get(a[3]));
        int end = apk.length - 22; // no zip comment
        ByteBuffer b = ByteBuffer.wrap(apk).order(ByteOrder.LITTLE_ENDIAN);
        if (b.getInt(end) != 0x06054b50) throw new IOException("not a plain zip");
        int dir = b.getInt(end + 16);
        byte[] files = Arrays.copyOfRange(apk, 0, dir), list = Arrays.copyOfRange(apk, dir, end), tail = Arrays.copyOfRange(apk, end, apk.length);

        byte[] data = join(sized(sized(u32(RSA_SHA256), sized(digest(files, list, tail)))), sized(sized(cert.getEncoded())), sized());
        Signature s = Signature.getInstance("SHA256withRSA");
        s.initSign(key);
        s.update(data);
        byte[] signer = sized(sized(data), sized(sized(u32(RSA_SHA256), sized(s.sign()))), sized(cert.getPublicKey().getEncoded()));
        byte[] value = sized(signer);
        byte[] pair = join(u64(4 + value.length), u32(0x7109871a), value);
        long size = pair.length + 8 + 16;
        byte[] block = join(u64(size), pair, u64(size), "APK Sig Block 42".getBytes("US-ASCII"));

        ByteBuffer.wrap(tail).order(ByteOrder.LITTLE_ENDIAN).putInt(16, dir + block.length);
        Files.write(Paths.get(a[4]), join(files, block, list, tail));
    }
}
