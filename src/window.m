// Loaded into scrcpy: no title bar, rounded corners, and traffic lights that float above the phone.
#import <AppKit/AppKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#include <notify.h>

static const CGFloat lightsWidth = 78, lightsHeight = 28, lightsGap = 6, barSpace = 50; // keep in step with NavBar.swift

@interface PhoneLights : NSView
@property(weak) NSWindow *phone;
@end

static NSPanel *lights;
static PhoneLights *lightsView;
static NSRect unzoomed;

@implementation PhoneLights {
    BOOL inside, dragging;
    int pressed;
    NSPoint from, origin;
}

- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *a in self.trackingAreas.copy) [self removeTrackingArea:a];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds
        options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)e { inside = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)e { inside = NO; self.needsDisplay = YES; }

- (NSRect)light:(int)i { return NSMakeRect(13 + i * 20, (lightsHeight - 12) / 2, 12, 12); }

- (int)lightAt:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    for (int i = 0; i < 3; i++) if (NSPointInRect(p, NSInsetRect([self light:i], -3, -5))) return i;
    return -1;
}

- (void)drawRect:(NSRect)r {
    NSRect edge = NSInsetRect(self.bounds, 0.5, 0.5);
    [[NSColor colorWithWhite:1 alpha:0.14] setStroke];
    [[NSBezierPath bezierPathWithRoundedRect:edge xRadius:edge.size.height / 2 yRadius:edge.size.height / 2] stroke];
    NSArray *colors = @[[NSColor colorWithSRGBRed:1 green:0.37 blue:0.34 alpha:1],
                        [NSColor colorWithSRGBRed:1 green:0.74 blue:0.18 alpha:1],
                        [NSColor colorWithSRGBRed:0.16 green:0.78 blue:0.25 alpha:1]];
    for (int i = 0; i < 3; i++) {
        NSRect l = [self light:i];
        [colors[i] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:l] fill];
        if (!inside) continue;
        NSBezierPath *p = [NSBezierPath bezierPath];
        CGFloat x = NSMidX(l), y = NSMidY(l), d = i == 0 ? 2.4 : 3;
        if (i == 0) {
            [p moveToPoint:NSMakePoint(x - d, y - d)]; [p lineToPoint:NSMakePoint(x + d, y + d)];
            [p moveToPoint:NSMakePoint(x - d, y + d)]; [p lineToPoint:NSMakePoint(x + d, y - d)];
        } else {
            [p moveToPoint:NSMakePoint(x - d, y)]; [p lineToPoint:NSMakePoint(x + d, y)];
            if (i == 2) { [p moveToPoint:NSMakePoint(x, y - d)]; [p lineToPoint:NSMakePoint(x, y + d)]; }
        }
        p.lineWidth = 1.4;
        p.lineCapStyle = NSLineCapStyleRound;
        [[NSColor colorWithWhite:0 alpha:0.6] setStroke];
        [p stroke];
    }
}

// Drag anywhere here, even from a light, to move the phone.
- (void)mouseDown:(NSEvent *)e {
    pressed = [self lightAt:e];
    dragging = NO;
    from = NSEvent.mouseLocation;
    origin = self.phone.frame.origin;
}

- (void)mouseDragged:(NSEvent *)e {
    NSPoint m = NSEvent.mouseLocation;
    if (!dragging && hypot(m.x - from.x, m.y - from.y) < 4) return;
    dragging = YES;
    [self.phone setFrameOrigin:NSMakePoint(origin.x + m.x - from.x, origin.y + m.y - from.y)];
}

- (void)mouseUp:(NSEvent *)e {
    NSWindow *w = self.phone;
    if (dragging || pressed < 0 || [self lightAt:e] != pressed) return;
    if (pressed == 0) { if ([w.delegate respondsToSelector:@selector(windowShouldClose:)]) [w.delegate windowShouldClose:w]; }
    else if (pressed == 1) [w miniaturize:nil];
    else [self zoomPhone:w];
}

// As large as fits with the floating controls, keeping its shape; again to go back.
- (void)zoomPhone:(NSWindow *)w {
    NSRect v = w.screen.visibleFrame, f = w.frame;
    CGFloat top = lightsHeight + lightsGap, room = v.size.height - top - barSpace - lightsGap;
    CGFloat scale = MIN(room / f.size.height, v.size.width / f.size.width);
    if (fabs(scale - 1) < 0.02 && unzoomed.size.width > 0) {
        [w setFrame:unzoomed display:YES animate:YES];
        return;
    }
    unzoomed = f;
    NSSize s = NSMakeSize(round(f.size.width * scale), round(f.size.height * scale));
    CGFloat x = MIN(MAX(NSMidX(f) - s.width / 2, NSMinX(v)), NSMaxX(v) - s.width);
    [w setFrame:NSMakeRect(x, NSMaxY(v) - top - s.height, s.width, s.height) display:YES animate:YES];
}
@end

static void placeLights(void) {
    NSWindow *w = lightsView.phone;
    if (!w) return;
    NSRect f = w.frame;
    NSPoint o = NSMakePoint(NSMinX(f), NSMaxY(f) + lightsGap);
    // Over the phone's top corner if there's no room above it.
    if (w.screen && o.y + lightsHeight > NSMaxY(w.screen.visibleFrame) + 1)
        o = NSMakePoint(NSMinX(f) + 8, MIN(NSMaxY(f), NSMaxY(w.screen.visibleFrame)) - lightsHeight - 8);
    if (!NSEqualPoints(o, lights.frame.origin)) [lights setFrameOrigin:o];
}

static void showLights(BOOL on) {
    NSWindow *w = lightsView.phone;
    if (!w) return;
    if (on) {
        if (!w.isVisible || w.isMiniaturized) return;
        placeLights();
        if (lights.parentWindow != w) [w addChildWindow:lights ordered:NSWindowAbove];
    }
    lights.ignoresMouseEvents = !on;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
        c.duration = on ? 0.15 : 0.3;
        lights.animator.alphaValue = on ? 1 : 0;
    }];
}

// SDL sets the style again when it changes, so always let the picture run under the title bar.
static NSUInteger full(NSUInteger style) {
    return style & NSWindowStyleMaskTitled ? style | NSWindowStyleMaskFullSizeContentView : style;
}
typedef void *(*Init)(void *, SEL, NSRect, NSUInteger, NSUInteger, BOOL, void *);
typedef void (*SetStyle)(void *, SEL, NSUInteger);
static Init oldInit;
static SetStyle oldSetStyle;
static void *newInit(void *self, SEL c, NSRect r, NSUInteger style, NSUInteger b, BOOL d, void *s) {
    return oldInit(self, c, r, full(style), b, d, s);
}
static void newSetStyle(void *self, SEL c, NSUInteger style) { oldSetStyle(self, c, full(style)); }

void dressWindow(NSWindow *w) {
    w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    w.titlebarAppearsTransparent = YES;
    w.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    w.titleVisibility = NSWindowTitleHidden;
    w.backgroundColor = [NSColor colorWithWhite:0.09 alpha:1];
    w.movable = NO; // otherwise the top of the phone would drag the window instead of taking taps
    for (NSView *v in w.contentView.superview.subviews)
        if ([v.className isEqualToString:@"NSTitlebarContainerView"]) v.hidden = YES;
    if (lights) return;
    NSRect r = NSMakeRect(0, 0, lightsWidth, lightsHeight);
    lights = [[NSPanel alloc] initWithContentRect:r styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                          backing:NSBackingStoreBuffered defer:NO];
    lights.opaque = NO;
    lights.backgroundColor = NSColor.clearColor;
    lights.hasShadow = NO;
    lights.hidesOnDeactivate = NO;
    lights.releasedWhenClosed = NO;
    lights.alphaValue = 0;
    lights.ignoresMouseEvents = YES;
    NSVisualEffectView *blur = [[NSVisualEffectView alloc] initWithFrame:r];
    blur.material = NSVisualEffectMaterialHUDWindow;
    blur.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    blur.state = NSVisualEffectStateActive;
    blur.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    blur.maskImage = [NSImage imageWithSize:r.size flipped:NO drawingHandler:^BOOL(NSRect m) {
        [NSColor.blackColor setFill];
        [[NSBezierPath bezierPathWithRoundedRect:m xRadius:lightsHeight / 2 yRadius:lightsHeight / 2] fill];
        return YES;
    }];
    lightsView = [[PhoneLights alloc] initWithFrame:r];
    lightsView.phone = w;
    [blur addSubview:lightsView];
    lights.contentView = blur;
    for (NSNotificationName n in @[NSWindowDidMoveNotification, NSWindowDidResizeNotification])
        [NSNotificationCenter.defaultCenter addObserverForName:n object:w queue:nil usingBlock:^(NSNotification *x) { placeLights(); }];
    // My Phone says when the mouse is over the phone or its controls.
    char name[64];
    snprintf(name, sizeof name, "local.myphone.hover.%d", getpid());
    int t;
    void (^update)(int) = ^(int token) {
        uint64_t on = 0;
        notify_get_state(token, &on);
        showLights(on == 1);
    };
    notify_register_dispatch(name, &t, dispatch_get_main_queue(), update);
    update(t);
    // Dragging My Phone's navigation bar moves the phone.
    snprintf(name, sizeof name, "local.myphone.move.%d", getpid());
    notify_register_dispatch(name, &t, dispatch_get_main_queue(), ^(int token) {
        uint64_t to = 0;
        notify_get_state(token, &to);
        [lightsView.phone setFrameOrigin:NSMakePoint((int32_t)(to >> 32), (int32_t)to)];
    });
}

// Shows as My Phone in the Dock and menu bar, not scrcpy. There's no public way to do this for the Dock.
static void setName(void) {
    CFTypeRef (*app)(void) = dlsym(RTLD_DEFAULT, "_LSGetCurrentApplicationASN");
    OSStatus (*set)(int, CFTypeRef, CFStringRef, CFStringRef, CFDictionaryRef *) = dlsym(RTLD_DEFAULT, "_LSSetApplicationInformationItem");
    CFStringRef *key = dlsym(RTLD_DEFAULT, "_kLSDisplayNameKey");
    if (app && set && key && app()) set(-2, app(), *key, CFSTR("My Phone"), NULL); // -2 is this login session
}

__attribute__((constructor)) static void setupWindow(void) {
    Class c = objc_getClass("SDL3Window");
    if (!c) return;
    NSMutableDictionary *info = (NSMutableDictionary *)NSBundle.mainBundle.infoDictionary;
    if ([info isKindOfClass:NSMutableDictionary.class]) info[@"CFBundleName"] = @"My Phone";
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *n) { setName(); }];
    SEL i = @selector(initWithContentRect:styleMask:backing:defer:screen:), s = @selector(setStyleMask:);
    Method mi = class_getInstanceMethod(c, i), ms = class_getInstanceMethod(c, s);
    oldInit = (Init)method_getImplementation(mi);
    oldSetStyle = (SetStyle)method_getImplementation(ms);
    class_replaceMethod(c, i, (IMP)newInit, method_getTypeEncoding(mi));
    class_replaceMethod(c, s, (IMP)newSetStyle, method_getTypeEncoding(ms));
}
