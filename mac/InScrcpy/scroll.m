// Loaded into scrcpy: finger-drag scrolling, navigation keys, right-click menu.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <SDL3/SDL_events.h>
#include <dlfcn.h>
#include <math.h>
#include <notify.h>
#include <signal.h>
#include <time.h>

BOOL myphonePasscodeShowing(void); // window.m
void myphonePasscodeKey(int what);

typedef void (*Scroll)(id, SEL, NSEvent *);
static Scroll original;
static double speed = 1.0;
static BOOL tracking, down;
static NSPoint start, moved; // points, measured from the window's top left
static NSSize size;

static void touch(SDL_EventType type) {
    static bool (*push)(SDL_Event *);
    if (!push) push = (bool (*)(SDL_Event *))dlsym(RTLD_DEFAULT, "SDL_PushEvent");
    if (!push) return;
    SDL_Event e;
    SDL_zero(e);
    e.type = type;
    e.tfinger.touchID = 77;
    e.tfinger.fingerID = 77;
    e.tfinger.x = (start.x + moved.x) / size.width;
    e.tfinger.y = (start.y + moved.y) / size.height;
    e.tfinger.pressure = type == SDL_EVENT_FINGER_UP ? 0 : 1;
    push(&e);
}

static void lift(void) {
    if (down) touch(SDL_EVENT_FINGER_UP);
    down = tracking = NO;
}

// A mouse wheel moves a finger too: it goes down at the pointer once the wheel has moved it a little (so it's never a
// tap), follows the wheel, and lifts once the wheel has been still for a moment. Lifting only after a pause means Android
// sees a finger at rest, so the page doesn't glide on. At the screen's edge the finger lifts and starts again.
// Wheels report either points (smooth scrolling, as with Logi Options+) or lines (notches), and no gesture phases.
static int wheelRound;
static BOOL wheeling, lifting;
static NSPoint pending; // turned while lifting at an edge

static void wheelStart(NSWindow *w) {
    size = w.contentView.bounds.size;
    NSPoint p = [w convertPointFromScreen:NSEvent.mouseLocation];
    start.x = fmin(fmax(p.x, size.width * 0.15), size.width * 0.85);
    start.y = fmin(fmax(size.height - p.y, size.height * 0.15), size.height * 0.85);
    moved = NSZeroPoint;
    down = NO;
    wheeling = YES;
}

static void wheelMove(NSPoint d);

static void wheelLiftLater(double seconds) {
    int mine = ++wheelRound;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (mine != wheelRound || !wheeling) return;
        lift();
        wheeling = lifting = NO;
        NSPoint d = pending;
        pending = NSZeroPoint;
        NSWindow *w = NSApp.keyWindow ?: NSApp.windows.firstObject;
        if (w && hypot(d.x, d.y) >= 1) { wheelStart(w); wheelMove(d); } // carry on from the starting point
    });
}

static void wheelMove(NSPoint d) {
    NSPoint next = NSMakePoint(moved.x + d.x, moved.y + d.y);
    double x = start.x + next.x, y = start.y + next.y;
    double cx = fmin(fmax(x, size.width * 0.05), size.width * 0.95), cy = fmin(fmax(y, size.height * 0.04), size.height * 0.96);
    BOOL edge = cx != x || cy != y;
    if (edge) {
        pending = NSMakePoint(x - cx, y - cy);
        next = NSMakePoint(cx - start.x, cy - start.y);
    }
    moved = next;
    if (!down && hypot(moved.x, moved.y) >= 12) { // real movement first, so it never counts as a tap
        NSPoint m = moved;
        moved = NSZeroPoint;
        touch(SDL_EVENT_FINGER_DOWN);
        down = YES;
        moved = m;
    }
    if (down) touch(SDL_EVENT_FINGER_MOTION);
    if (edge) lifting = YES;
    wheelLiftLater(edge ? 0.08 : 0.15);
}

static void wheel(NSEvent *e) {
    if (tracking) return; // a trackpad gesture is under way
    double k = e.hasPreciseScrollingDeltas ? 1 : 30; // a notch is a line; make it a short swipe
    NSPoint d = NSMakePoint(e.scrollingDeltaX * k * speed, e.scrollingDeltaY * k * speed);
    if (d.x == 0 && d.y == 0) return;
    if (lifting) { pending.x += d.x; pending.y += d.y; return; } // keep what comes while lifting at an edge
    NSWindow *w = e.window ?: NSApp.windows.firstObject;
    if (!w || w.contentView.bounds.size.width < 1) return;
    if (!wheeling) wheelStart(w);
    wheelMove(d);
}

static void scroll(id self, SEL cmd, NSEvent *e) {
    // Wheels: no gesture phases. Trackpads and Magic Mouse: phases, handled below.
    if (!e.hasPreciseScrollingDeltas || (e.phase == NSEventPhaseNone && e.momentumPhase == NSEventPhaseNone)) { wheel(e); return; }
    if (e.momentumPhase != NSEventPhaseNone) return; // the phone does its own gliding
    if (wheeling) { wheelRound++; lift(); wheeling = lifting = NO; pending = NSZeroPoint; }
    if (e.phase & NSEventPhaseBegan) {
        lift();
        NSWindow *w = e.window ?: NSApp.windows.firstObject;
        size = w.contentView.bounds.size;
        if (size.width < 1 || size.height < 1) return;
        NSPoint p = [w convertPointFromScreen:NSEvent.mouseLocation];
        // Stay off the edges, where Android has its own gestures.
        start.x = fmin(fmax(p.x, size.width * 0.1), size.width * 0.9);
        start.y = fmin(fmax(size.height - p.y, size.height * 0.06), size.height * 0.94);
        moved = NSZeroPoint;
        tracking = YES;
    }
    if (!tracking) return;
    double dx = e.scrollingDeltaX * speed, dy = e.scrollingDeltaY * speed;
    if (dx != 0 || dy != 0) {
        NSPoint next = NSMakePoint(moved.x + dx, moved.y + dy);
        // Wait for real movement so a light touch never counts as a tap.
        if (!down && hypot(next.x, next.y) >= 12) {
            moved = NSZeroPoint;
            touch(SDL_EVENT_FINGER_DOWN);
            down = YES;
        }
        moved = next;
        if (down) touch(SDL_EVENT_FINGER_MOTION);
    }
    if (e.phase & (NSEventPhaseEnded | NSEventPhaseCancelled)) lift();
}

// Esc = Back. Backspace = Back, Space = Home, Shift on its own = Recent apps, unless the user is typing.
static int navToken = NOTIFY_TOKEN_INVALID;
static double lastClick, lastTyped, shiftAt;
static BOOL shiftAlone, backDown, escDown, spaceDown, freeze, windowUp;

static double now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }

static BOOL navKeys(void) {
    uint64_t on = 0;
    notify_get_state(navToken, &on); // set by My Phone while the phone's keyboard is closed
    // That state lags slightly, so hold off right after a click or after typing.
    return on == 1 && now() - lastClick > 1.2 && now() - lastTyped > 3;
}

static void pushKeyMod(SDL_Keycode key, bool isDown, SDL_Keymod mod) {
    bool (*push)(SDL_Event *) = (bool (*)(SDL_Event *))dlsym(RTLD_DEFAULT, "SDL_PushEvent");
    SDL_Event e;
    SDL_zero(e);
    e.type = isDown ? SDL_EVENT_KEY_DOWN : SDL_EVENT_KEY_UP;
    e.key.key = key;
    e.key.mod = mod;
    e.key.down = isDown;
    if (push) push(&e);
}

// Left Alt is scrcpy's shortcut modifier.
static void pushKey(SDL_Keycode key, bool isDown) { pushKeyMod(key, isDown, SDL_KMOD_LALT); }

static BOOL closing, closed;

static void finishClosing(void) {
    if (closed) return;
    closed = YES;
    bool (*push)(SDL_Event *) = (bool (*)(SDL_Event *))dlsym(RTLD_DEFAULT, "SDL_PushEvent");
    SDL_Event e;
    SDL_zero(e);
    e.type = SDL_EVENT_QUIT;
    if (push) push(&e);
}

// Hides the window right away, but lets My Phone lock the phone before scrcpy ends. See windowClosed in Companion.swift.
static BOOL waitToClose(void) {
    if (closed) return NO;
    if (closing) return YES;
    char name[64];
    int t;
    uint64_t wait = 0;
    snprintf(name, sizeof name, "local.myphone.close.%d", getpid());
    if (notify_register_check(name, &t) == NOTIFY_STATUS_OK) { notify_get_state(t, &wait); notify_cancel(t); }
    if (wait != 1) return NO;
    closing = YES;
    snprintf(name, sizeof name, "local.myphone.closed.%d", getpid());
    notify_register_dispatch(name, &t, dispatch_get_main_queue(), ^(int x) { finishClosing(); });
    dispatch_async(dispatch_get_main_queue(), ^{ for (NSWindow *w in NSApp.windows) [w orderOut:nil]; });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ finishClosing(); });
    snprintf(name, sizeof name, "local.myphone.closing.%d", getpid());
    notify_post(name);
    return YES;
}

static bool SDLCALL filter(void *data, SDL_Event *e) {
    // Closing the window also ends the connection; that isn't a drop.
    if (e->type == SDL_EVENT_QUIT || e->type == SDL_EVENT_WINDOW_CLOSE_REQUESTED) {
        freeze = NO;
        if (waitToClose()) return false;
    }
    // When the connection drops, keep the last picture on screen and let My Phone take over.
    // Event numbers from scrcpy 5.0.1: disconnected, demuxer error, controller error.
    if (freeze && e->type >= SDL_EVENT_USER) {
        Uint32 n = e->type - SDL_EVENT_USER;
        if (windowUp && (n == 2 || n == 5 || n == 9)) {
            char name[64];
            snprintf(name, sizeof name, "local.myphone.lost.%d", getpid());
            notify_post(name);
            return false;
        }
    }
    // On the passcode screen, let the overlay draw a dot per key (it never sees which key).
    if (e->type == SDL_EVENT_KEY_DOWN && !e->key.repeat && myphonePasscodeShowing()
        && !(e->key.mod & (SDL_KMOD_GUI | SDL_KMOD_CTRL | SDL_KMOD_ALT))) {
        SDL_Keycode k = e->key.key;
        if (k == SDLK_BACKSPACE) myphonePasscodeKey(2);
        else if (k == SDLK_RETURN || k == SDLK_KP_ENTER) myphonePasscodeKey(3);
        else if ((k >= SDLK_0 && k <= SDLK_9) || (k >= SDLK_A && k <= SDLK_Z) || (k >= SDLK_KP_1 && k <= SDLK_KP_0) || (k > 0x20 && k < 0x7f))
            myphonePasscodeKey(1);
    }
    if (e->type == SDL_EVENT_KEY_DOWN || e->type == SDL_EVENT_TEXT_INPUT) {
        uint64_t state = 0;
        notify_get_state(navToken, &state);
        // Paused, or an app is hidden: nothing reaches the phone. Only window shortcuts and our screen on/off key work.
        if (state == 2) {
            if (e->type == SDL_EVENT_TEXT_INPUT || !(e->key.mod & (SDL_KMOD_LGUI | SDL_KMOD_LALT))) return false;
            SDL_Keycode k = e->key.key;
            if (k != SDLK_O && k != SDLK_Q && k != SDLK_F && k != SDLK_G && k != SDLK_W) return false;
        }
    }
    // My Phone pastes images; scrcpy only knows text.
    if ((e->type == SDL_EVENT_KEY_DOWN || e->type == SDL_EVENT_KEY_UP) && e->key.key == SDLK_V
        && (e->key.mod & (SDL_KMOD_GUI | SDL_KMOD_CTRL | SDL_KMOD_LALT)) && !(e->key.mod & SDL_KMOD_SHIFT)) {
        static int token = NOTIFY_TOKEN_INVALID;
        char name[64];
        snprintf(name, sizeof name, "local.myphone.clip.%d", getpid());
        if (token == NOTIFY_TOKEN_INVALID) notify_register_check(name, &token);
        uint64_t image = 0;
        notify_get_state(token, &image);
        if (image == 1) {
            snprintf(name, sizeof name, "local.myphone.paste.%d", getpid());
            if (e->type == SDL_EVENT_KEY_DOWN && !e->key.repeat) notify_post(name);
            return false;
        }
    }
    // My Phone sends dropped files, so it can show how it's going.
    if (e->type == SDL_EVENT_DROP_FILE && e->drop.data) {
        NSString *path = [NSString stringWithUTF8String:e->drop.data];
        NSString *name = [NSString stringWithFormat:@"local.myphone.drop.%d", getpid()];
        if (path) [NSDistributedNotificationCenter.defaultCenter postNotificationName:name object:nil
                                                                             userInfo:@{@"path": path} deliverImmediately:YES];
        return false;
    }
    if (e->type == SDL_EVENT_MOUSE_BUTTON_DOWN || e->type == SDL_EVENT_MOUSE_BUTTON_UP) {
        shiftAlone = NO;
        if (e->button.button == SDL_BUTTON_RIGHT) {
            if (e->type == SDL_EVENT_MOUSE_BUTTON_DOWN) notify_post("local.myphone.menu");
            return false;
        }
        lastClick = now();
    } else if (e->type == SDL_EVENT_KEY_DOWN) {
        SDL_Keycode k = e->key.key;
        SDL_Keymod mods = e->key.mod & (SDL_KMOD_CTRL | SDL_KMOD_ALT | SDL_KMOD_GUI | SDL_KMOD_SHIFT);
        if (k == SDLK_LSHIFT || k == SDLK_RSHIFT) {
            if (!e->key.repeat) {
                shiftAlone = !(mods & ~SDL_KMOD_SHIFT) && navKeys();
                shiftAt = now();
            }
            return true;
        }
        shiftAlone = NO;
        if (k == SDLK_ESCAPE && !mods) { // scrcpy's Back shortcut is Left Alt + Backspace
            escDown = YES;
            e->key.key = SDLK_BACKSPACE;
            e->key.mod = SDL_KMOD_LALT;
        } else if (k == SDLK_BACKSPACE && !mods && (e->key.repeat ? backDown : navKeys())) {
            backDown = YES;
            e->key.mod = SDL_KMOD_LALT;
        } else if (k == SDLK_SPACE && !mods && (e->key.repeat ? spaceDown : navKeys())) {
            spaceDown = YES;
            e->key.key = SDLK_H;
            e->key.mod = SDL_KMOD_LALT;
        } else if (k > 0x20 && k < 0x7f && !(mods & ~SDL_KMOD_SHIFT)) {
            lastTyped = now();
        }
    } else if (e->type == SDL_EVENT_KEY_UP) {
        SDL_Keycode k = e->key.key;
        if (k == SDLK_ESCAPE && escDown) {
            escDown = NO;
            e->key.key = SDLK_BACKSPACE;
            e->key.mod = SDL_KMOD_LALT;
        } else if (k == SDLK_BACKSPACE && backDown) {
            backDown = NO;
            e->key.mod = SDL_KMOD_LALT;
        } else if (k == SDLK_SPACE && spaceDown) {
            spaceDown = NO;
            e->key.key = SDLK_H;
            e->key.mod = SDL_KMOD_LALT;
        } else if ((k == SDLK_LSHIFT || k == SDLK_RSHIFT) && shiftAlone && now() - shiftAt < 0.5) {
            shiftAlone = NO;
            dispatch_async(dispatch_get_main_queue(), ^{ pushKey(SDLK_S, true); pushKey(SDLK_S, false); });
        }
    } else if (e->type == SDL_EVENT_TEXT_INPUT && spaceDown && e->text.text && !strcmp(e->text.text, " ")) {
        return false;
    }
    return true;
}

void dressWindow(NSWindow *w); // window.m

static void style(NSWindow *w) {
    if (!(w.styleMask & NSWindowStyleMaskTitled)) return;
    if (w.isVisible) windowUp = YES;
    dressWindow(w);
}

__attribute__((constructor)) static void setup(void) {
    unsetenv("DYLD_INSERT_LIBRARIES"); // don't pass this on to adb
    // Once the stream has ended (paused, or the connection dropped) the window stays on its last picture, and anything
    // still written to the closed connection (keyboard.m writes to it directly) must fail, not end the process.
    signal(SIGPIPE, SIG_IGN);
    if (!objc_getClass("SDL3Cocoa_WindowListener")) return;
    notify_register_check("local.myphone.nav", &navToken);
    // Turn the phone's own screen off / on while mirroring continues.
    int t;
    notify_register_dispatch("local.myphone.screenoff", &t, dispatch_get_main_queue(), ^(int x) {
        pushKeyMod(SDLK_O, true, SDL_KMOD_LALT); pushKeyMod(SDLK_O, false, SDL_KMOD_LALT);
    });
    notify_register_dispatch("local.myphone.focus", &t, dispatch_get_main_queue(), ^(int x) {
        if (@available(macOS 14, *)) [NSApp activate]; // accepts the focus My Phone hands over
        else [NSApp activateIgnoringOtherApps:YES];
        for (NSWindow *w in NSApp.windows) if (w.isVisible && (w.styleMask & NSWindowStyleMaskTitled)) [w makeKeyAndOrderFront:nil];
        // If the hand-over didn't happen, take it.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (NSApp.isActive) return;
            [NSApp activateIgnoringOtherApps:YES];
            for (NSWindow *w in NSApp.windows) if (w.isVisible && (w.styleMask & NSWindowStyleMaskTitled)) [w makeKeyAndOrderFront:nil];
        });
    });
    // My Phone closes the window before the Mac sleeps, the same way as clicking close, so the phone's screen stays off.
    char quit[64];
    snprintf(quit, sizeof quit, "local.myphone.quit.%d", getpid());
    notify_register_dispatch(quit, &t, dispatch_get_main_queue(), ^(int x) {
        bool (*push)(SDL_Event *) = (bool (*)(SDL_Event *))dlsym(RTLD_DEFAULT, "SDL_PushEvent");
        SDL_Event e;
        SDL_zero(e);
        e.type = SDL_EVENT_QUIT;
        if (push) push(&e);
    });
    notify_register_dispatch("local.myphone.screenon", &t, dispatch_get_main_queue(), ^(int x) {
        pushKeyMod(SDLK_O, true, SDL_KMOD_LALT | SDL_KMOD_LSHIFT); pushKeyMod(SDLK_O, false, SDL_KMOD_LALT | SDL_KMOD_LSHIFT);
    });
    // Runs once scrcpy's event loop has started.
    dispatch_async(dispatch_get_main_queue(), ^{
        void (*set)(SDL_EventFilter, void *) = (void (*)(SDL_EventFilter, void *))dlsym(RTLD_DEFAULT, "SDL_SetEventFilter");
        if (set) set(filter, NULL);
        bool (*again)(const char *, const char *, int) = (bool (*)(const char *, const char *, int))dlsym(RTLD_DEFAULT, "SDL_SetHintWithPriority");
        if (again) again("SDL_MOUSE_FOCUS_CLICKTHROUGH", "0", 2); // in case starting SDL reset it; see below
        for (NSWindow *w in NSApp.windows) style(w);
    });
    for (NSNotificationName n in @[NSWindowDidBecomeKeyNotification, NSWindowDidChangeOcclusionStateNotification])
        [NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:nil usingBlock:^(NSNotification *x) { style(x.object); }];
    // scrcpy lets the click that brings its window forward through to the phone as a tap. Not here: that click only
    // brings the phone forward. SDL reads this each click; overriding outranks scrcpy setting it later.
    bool (*hint)(const char *, const char *, int) = (bool (*)(const char *, const char *, int))dlsym(RTLD_DEFAULT, "SDL_SetHintWithPriority");
    if (hint) hint("SDL_MOUSE_FOCUS_CLICKTHROUGH", "0", 2); // SDL_HINT_OVERRIDE
    freeze = getenv("MYPHONE_FREEZE") != NULL;
    const char *s = getenv("MYPHONE_SCROLL");
    if (s && atof(s) > 0) speed = atof(s);
    Method m = class_getInstanceMethod(objc_getClass("SDL3Cocoa_WindowListener"), @selector(scrollWheel:));
    if (!m) return;
    original = (Scroll)method_getImplementation(m);
    method_setImplementation(m, (IMP)scroll);
}
