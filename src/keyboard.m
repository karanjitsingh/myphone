// Loaded into scrcpy: unplugs its virtual keyboard while the phone is being used directly.
// With a keyboard plugged in, the phone's own keyboard shrinks to a small bar.
#import <Foundation/Foundation.h>
#include <notify.h>
#include <sys/socket.h>

// Message numbers from scrcpy 5.0.1.
enum { create = 12, destroy = 14 };
static uint8_t plug[512]; // scrcpy's own message that plugs the keyboard in
static size_t plugSize;
static int phone = -1, token = NOTIFY_TOKEN_INVALID;
static BOOL plugged;

static void update(void) {
    uint64_t away = 0;
    notify_get_state(token, &away);
    if (phone < 0 || plugged == (away != 1)) return;
    plugged = away != 1;
    uint8_t out[] = {destroy, plug[1], plug[2]};
    if (plugged) send(phone, plug, plugSize, 0); else send(phone, out, sizeof out, 0);
}

static ssize_t watchSend(int s, const void *data, size_t size, int flags) {
    ssize_t n = send(s, data, size, flags);
    static const uint8_t keyboard[] = {0x05, 0x01, 0x09, 0x06}; // how a keyboard describes itself
    if (phone < 0 && n == (ssize_t)size && size > 20 && size <= sizeof plug && *(const uint8_t *)data == create
        && memmem(data, size, keyboard, sizeof keyboard) && getenv("MYPHONE_FREEZE")) {
        memcpy(plug, data, size);
        plugSize = size;
        dispatch_async(dispatch_get_main_queue(), ^{ phone = s; plugged = YES; update(); });
    }
    return n;
}

__attribute__((used, section("__DATA,__interpose"))) static struct { const void *with, *what; } swap = {watchSend, send};

__attribute__((constructor)) static void setupKeyboard(void) {
    if (!getenv("MYPHONE_FREEZE")) return; // set by My Phone for this scrcpy version
    char name[64];
    snprintf(name, sizeof name, "local.myphone.keyboard.%d", getpid());
    notify_register_dispatch(name, &token, dispatch_get_main_queue(), ^(int t) { update(); });
}
