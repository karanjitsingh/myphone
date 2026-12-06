# Packs classes.dex, an icon and the manifest into an unsigned APK, without the Android SDK.
# Usage: package.py classes.dex icon.png out.apk
import struct, sys, zipfile
dex, icon, out = sys.argv[1:4]

def chunk(kind, head, body=b''):
    return struct.pack('<HHI', kind, 8 + len(head), 8 + len(head) + len(body)) + head + body

def pool(strings):
    data, offs = b'', []
    for s in strings:
        offs.append(len(data))
        u = s.encode('utf-16-le')
        data += struct.pack('<H', len(u) // 2) + u + b'\0\0'
    data += b'\0' * (-len(data) % 4)
    n = len(strings)
    return chunk(1, struct.pack('<IIIII', n, 0, 0, 28 + 4 * n, 0), struct.pack('<%dI' % n, *offs) + data)

ANDROID = 'http://schemas.android.com/apk/res/android'
IDS = {'theme': 0x01010000, 'permission': 0x01010006, 'label': 0x01010001, 'icon': 0x01010002, 'name': 0x01010003, 'exported': 0x01010010,
       'excludeFromRecents': 0x01010017, 'mimeType': 0x01010026, 'minSdkVersion': 0x0101020c, 'versionCode': 0x0101021b,
       'versionName': 0x0101021c, 'targetSdkVersion': 0x01010270, 'allowBackup': 0x01010280}
class Ref(int): pass
ICON, TRANSLUCENT = Ref(0x7f010000), Ref(0x01030010)

def el(tag, attrs=None, *kids): return tag, attrs or {}, kids
manifest = el('manifest', {'package': 'local.myphone.share', 'versionCode': 10, 'versionName': '10.0'},
    el('uses-sdk', {'minSdkVersion': 30, 'targetSdkVersion': 36}),
    el('uses-permission', {'name': 'android.permission.RECEIVE_BOOT_COMPLETED'}),
    el('uses-permission', {'name': 'android.permission.ACCESS_NETWORK_STATE'}),
    el('uses-permission', {'name': 'android.permission.INTERNET'}),  # only to check the program on this phone is listening
    el('uses-permission', {'name': 'android.permission.WRITE_SECURE_SETTINGS'}),  # granted by the Mac over adb
    el('application', {'label': 'My Phone', 'icon': ICON, 'allowBackup': False},
        el('activity', {'name': 'local.myphone.share.SendActivity', 'label': 'Send to Mac', 'theme': TRANSLUCENT,
                        'exported': True, 'excludeFromRecents': True},
            el('intent-filter', {},
                el('action', {'name': 'android.intent.action.SEND'}),
                el('action', {'name': 'android.intent.action.SEND_MULTIPLE'}),
                el('category', {'name': 'android.intent.category.DEFAULT'}),
                el('data', {'mimeType': '*/*'}))),
        el('activity', {'name': 'local.myphone.share.MainActivity', 'label': 'My Phone', 'exported': True},
            el('intent-filter', {},
                el('action', {'name': 'android.intent.action.MAIN'}),
                el('category', {'name': 'android.intent.category.LAUNCHER'}))),
        # Only the system, adb (which holds DUMP) and this app's own alarms can call it.
        el('receiver', {'name': 'local.myphone.share.Restart', 'exported': True, 'permission': 'android.permission.DUMP'},
            el('intent-filter', {},
                el('action', {'name': 'android.intent.action.BOOT_COMPLETED'}),
                el('action', {'name': 'android.intent.action.MY_PACKAGE_REPLACED'}),
                el('action', {'name': 'local.myphone.share.CHECK'}),
                el('action', {'name': 'local.myphone.share.TRUST'})))))

def xml(root):
    names = sorted(IDS, key=IDS.get)  # names with ids come first, in the same order as the id list
    strings = list(names)
    def s(x):
        if x not in strings: strings.append(x)
        return strings.index(x)
    s(ANDROID); s('android')
    def walk(e):
        tag, attrs, kids = e
        body = b''
        for k, v in sorted(attrs.items(), key=lambda a: IDS.get(a[0], 1 << 32)):
            raw = 0xffffffff
            if isinstance(v, bool): t, d = 0x12, 0xffffffff if v else 0
            elif isinstance(v, Ref): t, d = 0x01, int(v)
            elif isinstance(v, int): t, d = 0x10, v
            else: t, d = 0x03, s(v); raw = d
            body += struct.pack('<IIIHBBI', s(ANDROID) if k in IDS else 0xffffffff, s(k), raw, 8, 0, t, d)
        node = struct.pack('<II', 1, 0xffffffff)
        r = chunk(0x102, node, struct.pack('<IIHHHHHH', 0xffffffff, s(tag), 20, 20, len(attrs), 0, 0, 0) + body)
        for k in kids: r += walk(k)
        return r + chunk(0x103, node, struct.pack('<II', 0xffffffff, s(tag)))
    ns = struct.pack('<II', s('android'), s(ANDROID))
    node = struct.pack('<II', 1, 0xffffffff)
    body = chunk(0x100, node, ns) + walk(root) + chunk(0x101, node, ns)
    ids = chunk(0x180, b'', struct.pack('<%dI' % len(names), *[IDS[n] for n in names]))
    return chunk(3, b'', pool(strings) + ids + body)

def table():  # one resource: the icon
    types, keys = pool(['drawable']), pool(['icon'])
    spec = chunk(0x202, struct.pack('<BBHI', 1, 0, 0, 1), struct.pack('<I', 0))
    config = struct.pack('<I', 64) + b'\0' * 60
    entry = struct.pack('<HHI', 8, 0, 0) + struct.pack('<HBBI', 8, 0, 3, 0)
    kind = chunk(0x201, struct.pack('<BBHII', 1, 0, 0, 1, 84 + 4) + config, struct.pack('<I', 0) + entry)
    name = 'local.myphone.share'.encode('utf-16-le').ljust(256, b'\0')
    head = struct.pack('<I', 0x7f) + name + struct.pack('<IIIII', 288, 1, 288 + len(types), 1, 0)
    return chunk(2, struct.pack('<I', 1), pool(['res/icon.png']) + chunk(0x200, head, types + keys + spec + kind))

with zipfile.ZipFile(out, 'w') as z:
    def add(name, data):
        i = zipfile.ZipInfo(name, (2026, 1, 1, 0, 0, 0))
        i.extra = b'\0' * (-(z.fp.tell() + 30 + len(name)) % 4)  # uncompressed files have to start on a multiple of 4
        z.writestr(i, data)
    add('AndroidManifest.xml', xml(manifest))
    add('resources.arsc', table())
    add('res/icon.png', open(icon, 'rb').read())
    add('classes.dex', open(dex, 'rb').read())
