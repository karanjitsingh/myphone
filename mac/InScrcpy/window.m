// Loaded into scrcpy: no title bar, rounded corners, traffic lights that float above the phone, and the navigation bar below it.
// Both are child windows of the phone window, so macOS moves them with it.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>
#include <notify.h>

static const CGFloat lightsWidth = 78, lightsHeight = 28, lightsGap = 6, barSpace = 50; // keep in step with NavBar.swift
static const CGFloat barHeight = 44, barGap = 6, barCorner = 16;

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

// Back, Home and Recent apps. Presses go to My Phone, which sends them to the phone. Dragging moves the phone.
@interface PhoneBar : NSView
@property(weak) NSWindow *phone;
@end

static NSPanel *bar;
static PhoneBar *barView;
static int keyToken = NOTIFY_TOKEN_INVALID, hiddenToken = NOTIFY_TOKEN_INVALID;
static BOOL hoverOn;

@implementation PhoneBar {
    int pressed, over;
    BOOL dragging;
    NSPoint from, origin;
}

- (instancetype)initWithFrame:(NSRect)r {
    self = [super initWithFrame:r];
    pressed = over = -1;
    return self;
}

- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *a in self.trackingAreas.copy) [self removeTrackingArea:a];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds
        options:NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved | NSTrackingActiveAlways owner:self userInfo:nil]];
}

- (int)itemAt:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    if (!NSPointInRect(p, self.bounds)) return -1;
    return MIN(2, (int)(p.x / (self.bounds.size.width / 3)));
}

- (void)mouseMoved:(NSEvent *)e { int i = [self itemAt:e]; if (i != over) { over = i; self.needsDisplay = YES; } }
- (void)mouseExited:(NSEvent *)e { over = -1; self.needsDisplay = YES; }

- (void)drawRect:(NSRect)r {
    NSRect edge = NSInsetRect(self.bounds, 0.5, 0.5);
    [[NSColor colorWithWhite:1 alpha:0.14] setStroke];
    [[NSBezierPath bezierPathWithRoundedRect:edge xRadius:barCorner yRadius:barCorner] stroke];
    NSArray *names = @[@"chevron.left", @"circle", @"square.on.square"];
    CGFloat w = self.bounds.size.width / 3;
    for (int i = 0; i < 3; i++) {
        NSRect cell = NSMakeRect(i * w, 0, w, self.bounds.size.height);
        if (i == pressed || (i == over && pressed < 0)) {
            [[NSColor colorWithWhite:1 alpha:i == pressed ? 0.18 : 0.08] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(cell, 6, 5) xRadius:barCorner - 5 yRadius:barCorner - 5] fill];
        }
        NSImageSymbolConfiguration *c = [[NSImageSymbolConfiguration configurationWithPointSize:17 weight:NSFontWeightMedium]
            configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[NSColor.whiteColor]]];
        NSImage *img = [[NSImage imageWithSystemSymbolName:names[i] accessibilityDescription:nil] imageWithSymbolConfiguration:c];
        NSSize s = img.size;
        [img drawInRect:NSMakeRect(NSMidX(cell) - s.width / 2, NSMidY(cell) - s.height / 2, s.width, s.height)];
    }
}

- (void)mouseDown:(NSEvent *)e {
    pressed = [self itemAt:e];
    dragging = NO;
    from = NSEvent.mouseLocation;
    origin = self.phone.frame.origin;
    self.needsDisplay = YES;
}

- (void)mouseDragged:(NSEvent *)e {
    NSPoint m = NSEvent.mouseLocation;
    if (!dragging && hypot(m.x - from.x, m.y - from.y) < 4) return;
    if (!dragging) { dragging = YES; pressed = -1; self.needsDisplay = YES; }
    [self.phone setFrameOrigin:NSMakePoint(origin.x + m.x - from.x, origin.y + m.y - from.y)];
}

- (void)mouseUp:(NSEvent *)e {
    int p = pressed;
    pressed = -1;
    self.needsDisplay = YES;
    if (dragging || p < 0 || [self itemAt:e] != p) return;
    char name[64];
    snprintf(name, sizeof name, "local.myphone.navkey.%d", getpid());
    if (keyToken == NOTIFY_TOKEN_INVALID) notify_register_check(name, &keyToken);
    notify_set_state(keyToken, p + 1);
    notify_post(name);
}

- (void)rightMouseDown:(NSEvent *)e { notify_post("local.myphone.menu"); }
@end

// Below the phone, or over its bottom edge if there's no room on screen.
static void placeBar(void) {
    NSWindow *w = barView.phone;
    if (!w) return;
    NSRect f = w.frame, b = NSMakeRect(NSMinX(f), NSMinY(f) - barGap - barHeight, NSWidth(f), barHeight);
    if (w.screen && NSMinY(b) < NSMinY(w.screen.visibleFrame)) b.origin.y = NSMinY(f);
    if (!NSEqualRects(b, bar.frame)) [bar setFrame:b display:YES];
}

static void showBar(BOOL on) {
    NSWindow *w = barView.phone;
    if (!w) return;
    uint64_t hidden = 0;
    if (hiddenToken != NOTIFY_TOKEN_INVALID) notify_get_state(hiddenToken, &hidden);
    if (hidden == 1) on = NO; // turned off in the right-click menu
    if (on) {
        if (!w.isVisible || w.isMiniaturized) return;
        placeBar();
        if (bar.parentWindow != w) [w addChildWindow:bar ordered:NSWindowAbove];
    }
    bar.ignoresMouseEvents = !on;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
        c.duration = on ? 0.15 : 0.3;
        bar.animator.alphaValue = on ? 1 : 0;
    }];
}

static NSPanel *floatingPanel(NSRect r, CGFloat radius, NSView *content) {
    NSPanel *p = [[NSPanel alloc] initWithContentRect:r styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                              backing:NSBackingStoreBuffered defer:NO];
    p.opaque = NO;
    p.backgroundColor = NSColor.clearColor;
    p.hasShadow = NO;
    p.hidesOnDeactivate = NO;
    p.releasedWhenClosed = NO;
    p.alphaValue = 0;
    p.ignoresMouseEvents = YES;
    NSVisualEffectView *blur = [[NSVisualEffectView alloc] initWithFrame:r];
    blur.material = NSVisualEffectMaterialHUDWindow;
    blur.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    blur.state = NSVisualEffectStateActive;
    blur.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    blur.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    blur.maskImage = [NSImage imageWithSize:NSMakeSize(2 * radius + 1, 2 * radius + 1) flipped:NO drawingHandler:^BOOL(NSRect m) {
        [NSColor.blackColor setFill];
        [[NSBezierPath bezierPathWithRoundedRect:m xRadius:radius yRadius:radius] fill];
        return YES;
    }];
    blur.maskImage.capInsets = NSEdgeInsetsMake(radius, radius, radius, radius); // stretches with the width
    content.frame = blur.bounds;
    content.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [blur addSubview:content];
    p.contentView = blur;
    return p;
}

// Covers the phone's picture inside its own window, when the phone shows nothing useful (asleep, passcode, a hidden app)
// or while it's paused. My Phone says what to show; clicks go back to it.
@interface PhoneOverlay : NSView
@property(strong) NSTextField *title, *detail, *dots, *hint;
@property(strong) NSLayoutConstraint *twoLines; // the passcode's message keeps two lines' room, so nothing moves
@property(strong) NSButton *lock, *go;
@property(strong) NSImageView *icon;
@property(strong) NSImage *lockImage, *phoneImage;
@property(strong) NSProgressIndicator *spin;
@property(copy) NSString *kind;
@end

static PhoneOverlay *overlay;

static void tell(const char *what) {
    char name[64];
    snprintf(name, sizeof name, "local.myphone.overlay.%s.%d", what, getpid());
    notify_post(name);
}

@implementation PhoneOverlay
- (instancetype)initWithFrame:(NSRect)r {
    self = [super initWithFrame:r];
    self.wantsLayer = YES;
    self.layer.cornerRadius = barCorner;
    self.layer.masksToBounds = YES;
    _title = [NSTextField labelWithString:@""];
    _title.font = [NSFont systemFontOfSize:20 weight:NSFontWeightSemibold];
    _title.textColor = NSColor.whiteColor;
    _title.alignment = NSTextAlignmentCenter;
    _detail = [NSTextField wrappingLabelWithString:@""];
    _detail.font = [NSFont systemFontOfSize:14];
    _detail.alignment = NSTextAlignmentCenter;
    _detail.selectable = NO;
    _detail.preferredMaxLayoutWidth = 240; // wrap instead of growing past the window
    _lock = [NSButton buttonWithTitle:@" Lock phone" image:[NSImage imageWithSystemSymbolName:@"lock.fill" accessibilityDescription:nil]
                               target:self action:@selector(lockPressed)];
    _lock.attributedTitle = [[NSAttributedString alloc] initWithString:@" Lock phone" attributes:@{
        NSForegroundColorAttributeName: NSColor.whiteColor, NSFontAttributeName: [NSFont systemFontOfSize:14 weight:NSFontWeightMedium]}];
    _lock.imagePosition = NSImageLeading;
    _lock.imageHugsTitle = YES; // icon beside the words, not at the edge
    _lock.contentTintColor = NSColor.whiteColor;
    _lock.bordered = NO;
    _lock.wantsLayer = YES;
    _lock.layer.backgroundColor = [NSColor colorWithWhite:1 alpha:0.22].CGColor;
    _lock.layer.cornerRadius = 18;
    // For the passcode: a lock, and a dot for each key typed (the keys themselves go straight to the phone).
    NSImageSymbolConfiguration *big = [[NSImageSymbolConfiguration configurationWithPointSize:30 weight:NSFontWeightMedium]
        configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[NSColor.whiteColor]]];
    _lockImage = [[NSImage imageWithSystemSymbolName:@"lock.fill" accessibilityDescription:nil] imageWithSymbolConfiguration:big];
    _phoneImage = [[NSImage imageWithSystemSymbolName:@"iphone" accessibilityDescription:nil] imageWithSymbolConfiguration:big];
    _icon = [NSImageView imageViewWithImage:_lockImage];
    // Paused: the way back, plainly a button. Clicking anywhere else on the message does the same.
    _go = [NSButton buttonWithTitle:@"Continue here" target:self action:@selector(goPressed)];
    _go.attributedTitle = [[NSAttributedString alloc] initWithString:@"Continue here" attributes:@{
        NSForegroundColorAttributeName: NSColor.whiteColor, NSFontAttributeName: [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold]}];
    _go.bordered = NO;
    _go.wantsLayer = YES;
    _go.layer.backgroundColor = NSColor.systemBlueColor.CGColor;
    _go.layer.cornerRadius = 18;
    _spin = [NSProgressIndicator new];
    _spin.style = NSProgressIndicatorStyleSpinning;
    _spin.controlSize = NSControlSizeSmall;
    _spin.displayedWhenStopped = NO;
    _spin.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]; // light on the dark message
    _dots = [NSTextField labelWithString:@""];
    _dots.font = [NSFont systemFontOfSize:16.5 weight:NSFontWeightBold]; // 25% under the 22 they were
    _dots.textColor = NSColor.whiteColor;
    _dots.alignment = NSTextAlignmentCenter;
    _dots.wantsLayer = YES;
    _hint = [NSTextField labelWithString:@"Or unlock it on your phone."];
    _hint.font = [NSFont systemFontOfSize:12];
    _hint.textColor = [NSColor colorWithWhite:0.5 alpha:1];
    _hint.alignment = NSTextAlignmentCenter;
    NSStackView *stack = [NSStackView stackViewWithViews:@[_icon, _title, _dots, _detail, _spin, _go, _lock, _hint]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.spacing = 8;
    [stack setCustomSpacing:16 afterView:_icon];
    [stack setCustomSpacing:18 afterView:_detail];
    [stack setCustomSpacing:10 afterView:_go];
    [stack setCustomSpacing:28 afterView:_lock];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        [stack.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_detail.widthAnchor constraintLessThanOrEqualToConstant:240],
        [_detail.widthAnchor constraintLessThanOrEqualToAnchor:self.widthAnchor constant:-48],
        [_title.widthAnchor constraintLessThanOrEqualToAnchor:self.widthAnchor constant:-32],
        [_lock.widthAnchor constraintEqualToConstant:150],
        [_lock.heightAnchor constraintEqualToConstant:36],
        [_go.widthAnchor constraintEqualToConstant:150],
        [_go.heightAnchor constraintEqualToConstant:36]]];
    _twoLines = [_detail.heightAnchor constraintEqualToConstant:ceil([[NSLayoutManager new] defaultLineHeightForFont:_detail.font] * 2)];
    return self;
}
- (void)lockPressed { tell("lock"); }
- (void)goPressed { tell("click"); }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)mouseDown:(NSEvent *)e { tell("click"); }
- (void)rightMouseDown:(NSEvent *)e { notify_post("local.myphone.menu"); }
- (void)scrollWheel:(NSEvent *)e {} // never let anything through to a screen you can't see
@end

// Passcode: dots for the keys typed, "Checking…" after Return, and a shake if the phone is still locked afterwards.
static int typed, attempt;
static BOOL checking;
static NSString *const passcodeHelp = @"Type it on your keyboard, then press Return.";

static void showDots(void) {
    NSMutableString *d = [NSMutableString string];
    for (int i = 0; i < MIN(typed, 16); i++) [d appendString:i ? @" ●" : @"●"];
    // Keeps its room while empty, so the rest doesn't move when typing starts.
    overlay.dots.stringValue = typed ? d : @"●";
    overlay.dots.alphaValue = typed ? 1 : 0;
    overlay.dots.hidden = NO;
}

BOOL myphonePasscodeShowing(void) { return overlay && !overlay.hidden && [overlay.kind isEqualToString:@"passcode"]; }

// From scroll.m, as keys go to the phone: 1 a character, 2 delete, 3 Return.
void myphonePasscodeKey(int what) {
    if (!myphonePasscodeShowing()) return;
    if (what == 1) { if (checking) { checking = NO; typed = 0; } typed++; overlay.detail.stringValue = passcodeHelp; }
    else if (what == 2) { if (typed > 0) typed--; }
    else if (what == 3 && typed > 0 && !checking) {
        checking = YES;
        overlay.detail.stringValue = @"Checking…";
        int mine = ++attempt;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (mine != attempt || !checking || !myphonePasscodeShowing()) return;
            checking = NO; // still locked
            CAKeyframeAnimation *shake = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.x"];
            shake.values = @[@0, @-12, @12, @-8, @8, @-4, @0];
            shake.duration = 0.4;
            [overlay.dots.layer addAnimation:shake forKey:@"shake"];
            overlay.detail.stringValue = @"Wrong passcode. Try again.";
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ typed = 0; showDots(); });
        });
    }
    showDots();
}

static void showOverlay(NSWindow *w, NSDictionary *info) {
    NSString *kind = info[@"kind"];
    if (!w || !kind || [kind isEqualToString:@"none"]) { overlay.hidden = YES; overlay.kind = @"none"; typed = 0; checking = NO; return; }
    if (!overlay) overlay = [[PhoneOverlay alloc] initWithFrame:w.contentView.bounds];
    if (overlay.superview != w.contentView || w.contentView.subviews.lastObject != overlay) {
        overlay.frame = w.contentView.bounds;
        overlay.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [w.contentView addSubview:overlay positioned:NSWindowAbove relativeTo:nil];
    }
    // Solid, always: while paused the stream is ended, and a still picture under a message looks frozen.
    BOOL paused = [kind isEqualToString:@"paused"], continuing = [kind isEqualToString:@"continuing"];
    overlay.layer.backgroundColor = [NSColor colorWithWhite:0.09 alpha:1].CGColor;
    overlay.title.stringValue = info[@"title"] ?: @"";
    overlay.detail.stringValue = info[@"detail"] ?: @"";
    overlay.detail.hidden = overlay.detail.stringValue.length == 0;
    overlay.detail.textColor = [NSColor colorWithWhite:0.72 alpha:1];
    overlay.lock.hidden = overlay.go.hidden = !paused;
    if (continuing) [overlay.spin startAnimation:nil]; else [overlay.spin stopAnimation:nil];
    overlay.spin.hidden = !continuing;
    BOOL passcode = [kind isEqualToString:@"passcode"];
    if (passcode && ![overlay.kind isEqualToString:@"passcode"]) { typed = 0; checking = NO; } // a fresh lock screen
    overlay.kind = kind;
    overlay.hint.hidden = !passcode;
    overlay.icon.hidden = !(passcode || paused || continuing);
    overlay.icon.image = passcode ? overlay.lockImage : overlay.phoneImage;
    overlay.twoLines.active = passcode;
    if (passcode) {
        overlay.title.stringValue = @"Enter your passcode";
        if (!checking && ![overlay.detail.stringValue hasPrefix:@"Wrong"]) overlay.detail.stringValue = passcodeHelp;
        showDots();
    } else overlay.dots.hidden = YES;
    overlay.hidden = NO;
}



// The phone's shape, tall side over short side, learned from the window scrcpy first opens.
static CGFloat phoneRatio;
static BOOL fitting, upright = YES; // which way the phone was last seen; a wide snapped space doesn't turn it
static void keepMinimum(NSWindow *w);

// When macOS snaps the window into half the screen, or a resize leaves it a shape the phone isn't, scrcpy shows the phone
// small with black bars, and the window buttons and bar end up at the stretched window's edges. So shrink the window to
// the phone's shape within that space, leaving room for the buttons above and the bar below. Turning the phone is fine:
// that's the same shape on its side.

static void fitPhone(NSWindow *w) {
    if (fitting || w.inLiveResize || phoneRatio < 1 || !w.screen) return;
    NSRect f = w.frame, v = w.screen.visibleFrame;
    if (f.size.width < 50 || f.size.height < 50) return;
    CGFloat have = f.size.height / f.size.width;
    // The window already has the phone's shape, one way or the other (scrcpy resizes it when the phone turns).
    if (fabs(have / phoneRatio - 1) < 0.03) { upright = YES; return; }
    if (fabs(have * phoneRatio - 1) < 0.03) { upright = NO; return; }
    CGFloat want = upright ? phoneRatio : 1 / phoneRatio;
    NSRect room = NSIntersectionRect(f, v); // only the part that's on screen
    if (NSHeight(room) > NSHeight(v) * 0.85) { // filled the height, as a snapped window does: leave room for the controls
        room.origin.y += barSpace;
        room.size.height -= barSpace + lightsHeight + lightsGap;
    }
    CGFloat width = MAX(MIN(NSWidth(room), NSHeight(room) / want), w.minSize.width);
    NSSize s = NSMakeSize(round(width), round(width * want));
    NSRect to = NSMakeRect(round(NSMidX(room) - s.width / 2), round(NSMaxY(room) - s.height), s.width, s.height);
    // Never off screen.
    to.origin.x = MIN(MAX(to.origin.x, NSMinX(v)), NSMaxX(v) - s.width);
    to.origin.y = MIN(MAX(to.origin.y, NSMinY(v)), NSMaxY(v) - s.height);
    fitting = YES;
    [w setFrame:to display:YES animate:NO];
    fitting = NO;
}

// Waits until the window stops changing: macOS animates a snap through many sizes.
static void fitPhoneSoon(NSWindow *w) {
    static int round_;
    int mine = ++round_;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (mine == round_) fitPhone(w);
    });
}

// Can't be resized smaller than this across its narrow side, keeping the phone's shape (which turns with the phone).
static void keepMinimum(NSWindow *w) {
    const CGFloat narrow = 240;
    if (phoneRatio < 1) return;
    NSSize m = upright ? NSMakeSize(narrow, round(narrow * phoneRatio)) : NSMakeSize(round(narrow * phoneRatio), narrow);
    if (!NSEqualSizes(w.minSize, m)) w.minSize = m;
}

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
    lightsView = [[PhoneLights alloc] initWithFrame:r];
    lightsView.phone = w;
    lights = floatingPanel(r, lightsHeight / 2, lightsView);
    barView = [[PhoneBar alloc] initWithFrame:NSMakeRect(0, 0, 300, barHeight)];
    barView.phone = w;
    bar = floatingPanel(NSMakeRect(0, 0, 300, barHeight), barCorner, barView);
    for (NSNotificationName n in @[NSWindowDidMoveNotification, NSWindowDidResizeNotification])
        [NSNotificationCenter.defaultCenter addObserverForName:n object:w queue:nil usingBlock:^(NSNotification *x) {
            placeLights(); placeBar(); keepMinimum(w);
            if (n == NSWindowDidResizeNotification && !fitting) fitPhoneSoon(w);
        }];
    [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidEndLiveResizeNotification object:w queue:nil
                                                usingBlock:^(NSNotification *x) { fitPhoneSoon(w); }];
    NSSize first = w.frame.size;
    if (first.width > 50 && first.height > 50) phoneRatio = MAX(first.width, first.height) / MIN(first.width, first.height);
    keepMinimum(w);
    // My Phone says when the mouse is over the phone or its controls.
    char name[64];
    snprintf(name, sizeof name, "local.myphone.hover.%d", getpid());
    int t;
    void (^update)(int) = ^(int token) {
        uint64_t on = 0;
        notify_get_state(token, &on);
        hoverOn = on == 1;
        showLights(hoverOn);
        showBar(hoverOn);
    };
    notify_register_dispatch(name, &t, dispatch_get_main_queue(), update);
    update(t);
    // What My Phone wants shown over the phone.
    __weak NSWindow *phone = w;
    [NSDistributedNotificationCenter.defaultCenter addObserverForName:[NSString stringWithFormat:@"local.myphone.overlay.%d", getpid()]
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { showOverlay(phone, n.userInfo); }];
    // My Phone says whether the navigation bar is turned off.
    snprintf(name, sizeof name, "local.myphone.navbar.%d", getpid());
    notify_register_dispatch(name, &hiddenToken, dispatch_get_main_queue(), ^(int token) { showBar(hoverOn); });
    // My Phone can also move the phone.
    snprintf(name, sizeof name, "local.myphone.move.%d", getpid());
    notify_register_dispatch(name, &t, dispatch_get_main_queue(), ^(int token) {
        uint64_t to = 0;
        notify_get_state(token, &to);
        [lightsView.phone setFrameOrigin:NSMakePoint((int32_t)(to >> 32), (int32_t)to)];
    });
}

__attribute__((constructor)) static void setupWindow(void) {
    Class c = objc_getClass("SDL3Window");
    if (!c) return;
    SEL i = @selector(initWithContentRect:styleMask:backing:defer:screen:), s = @selector(setStyleMask:);
    Method mi = class_getInstanceMethod(c, i), ms = class_getInstanceMethod(c, s);
    oldInit = (Init)method_getImplementation(mi);
    oldSetStyle = (SetStyle)method_getImplementation(ms);
    class_replaceMethod(c, i, (IMP)newInit, method_getTypeEncoding(mi));
    class_replaceMethod(c, s, (IMP)newSetStyle, method_getTypeEncoding(ms));
}
