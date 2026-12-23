// Hush: native shell. Carries out what engine.js decides and hosts ui.html.
#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <JavaScriptCore/JavaScriptCore.h>
#import <QuartzCore/QuartzCore.h>
#import <ServiceManagement/ServiceManagement.h>
#import <Carbon/Carbon.h>
#include <dlfcn.h>

// ---------------------------------------------------------------- system controls
// Night Shift, True Tone, backlight and appearance have no public API. Every one of these is
// looked up at run time; when a macOS version lacks one, its control is hidden instead of crashing.

@protocol HushPrivate
- (BOOL)setStrength:(float)s commit:(BOOL)c;
- (BOOL)getStrength:(float *)s;
- (BOOL)setEnabled:(BOOL)e;
- (BOOL)getBlueLightStatus:(void *)st;
- (BOOL)supported;
- (BOOL)available;
- (BOOL)enabled;
- (NSArray *)copyKeyboardBacklightIDs;
- (float)brightnessForKeyboard:(unsigned long long)k;
- (BOOL)setBrightness:(float)b forKeyboard:(unsigned long long)k;
@end

static int (*pGetBright)(CGDirectDisplayID, float *);
static int (*pSetBright)(CGDirectDisplayID, float);
static bool (*pCanBright)(CGDirectDisplayID);
static bool (*pGetDark)(void);
static void (*pSetDark)(bool);
static bool (*pGetGray)(void);
static void (*pSetGray)(bool);
static id nightShift, trueTone, keyLight;
static unsigned long long keyID;

static BOOL Has(id o, NSArray *sels) {
    if (!o) return NO;
    for (NSString *s in sels) if (![o respondsToSelector:NSSelectorFromString(s)]) return NO;
    return YES;
}
static id Make(NSString *cls) { Class c = NSClassFromString(cls); return c ? [[c alloc] init] : nil; }

static void LoadSystemControls(void) {
    NSString *base = @"/System/Library/PrivateFrameworks/";
    void *ds = dlopen([[base stringByAppendingString:@"DisplayServices.framework/DisplayServices"] UTF8String], RTLD_LAZY);
    void *sl = dlopen([[base stringByAppendingString:@"SkyLight.framework/SkyLight"] UTF8String], RTLD_LAZY);
    void *ua = dlopen([[base stringByAppendingString:@"UniversalAccess.framework/UniversalAccess"] UTF8String], RTLD_LAZY);
    dlopen([[base stringByAppendingString:@"CoreBrightness.framework/CoreBrightness"] UTF8String], RTLD_LAZY);
    if (ds) {
        *(void **)&pGetBright = dlsym(ds, "DisplayServicesGetBrightness");
        *(void **)&pSetBright = dlsym(ds, "DisplayServicesSetBrightness");
        *(void **)&pCanBright = dlsym(ds, "DisplayServicesCanChangeBrightness");
    }
    if (sl) {
        *(void **)&pGetDark = dlsym(sl, "SLSGetAppearanceThemeLegacy");
        *(void **)&pSetDark = dlsym(sl, "SLSSetAppearanceThemeLegacy");
    }
    if (ua) {
        *(void **)&pGetGray = dlsym(ua, "UAGrayscaleIsEnabled");
        *(void **)&pSetGray = dlsym(ua, "UAGrayscaleSetEnabled");
    }
    @try {
        id n = Make(@"CBBlueLightClient");
        if (Has(n, @[@"setStrength:commit:", @"getStrength:", @"setEnabled:", @"getBlueLightStatus:"])) nightShift = n;
        id t = Make(@"CBTrueToneClient");
        if (Has(t, @[@"supported", @"available", @"enabled", @"setEnabled:"]) && [(id<HushPrivate>)t supported] && [(id<HushPrivate>)t available]) trueTone = t;
        id k = Make(@"KeyboardBrightnessClient");
        if (Has(k, @[@"copyKeyboardBacklightIDs", @"brightnessForKeyboard:", @"setBrightness:forKeyboard:"])) {
            NSArray *ids = [(id<HushPrivate>)k copyKeyboardBacklightIDs];
            if ([ids count]) { keyLight = k; keyID = [[ids objectAtIndex:0] unsignedLongLongValue]; }
        }
    } @catch (NSException *e) { NSLog(@"Hush: system controls: %@", e); }
}

static CGDirectDisplayID BrightnessDisplay(void) {   // the first display whose backlight we can drive
    if (!pGetBright || !pSetBright) return 0;
    CGDirectDisplayID ids[16]; uint32_t n = 0;
    if (CGGetActiveDisplayList(16, ids, &n) != kCGErrorSuccess) return 0;
    for (int pass = 0; pass < 2; pass++)
        for (uint32_t i = 0; i < n; i++) {
            float v = -1;
            if (pass == 0 && !CGDisplayIsBuiltin(ids[i])) continue;
            if (pCanBright && !pCanBright(ids[i])) continue;
            if (pGetBright(ids[i], &v) == 0 && v >= 0) return ids[i];
        }
    return 0;
}

static NSDictionary *ReadSystem(void) {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    @try {
        CGDirectDisplayID b = BrightnessDisplay(); float v = 0;
        if (b && pGetBright(b, &v) == 0) d[@"brightness"] = @((int)lroundf(v * 100));
        if (pGetDark && pSetDark) d[@"dark"] = @((BOOL)pGetDark());
        if (nightShift) {
            float s = 0; unsigned char st[256] = {0};   // larger than the real struct on purpose
            if ([(id<HushPrivate>)nightShift getStrength:&s]) d[@"nsStrength"] = @((int)lroundf(s * 100));
            if ([(id<HushPrivate>)nightShift getBlueLightStatus:st]) d[@"nsOn"] = @((BOOL)(st[1] != 0));  // {active, enabled, ...}
        }
        if (trueTone) d[@"trueTone"] = @((BOOL)[(id<HushPrivate>)trueTone enabled]);
        if (keyLight) d[@"keyLight"] = @((int)lroundf([(id<HushPrivate>)keyLight brightnessForKeyboard:keyID] * 100));
        if (@available(macOS 13.0, *)) d[@"login"] = @((BOOL)([SMAppService mainAppService].status == SMAppServiceStatusEnabled));
    } @catch (NSException *e) { NSLog(@"Hush: read: %@", e); }
    return d;
}

static void WriteSystem(NSString *key, double v) {
    @try {
        if ([key isEqualToString:@"brightness"]) { CGDirectDisplayID b = BrightnessDisplay(); if (b) pSetBright(b, (float)MAX(0.02, MIN(1, v / 100))); }
        else if ([key isEqualToString:@"dark"]) { if (pSetDark) pSetDark(v != 0); }
        else if ([key isEqualToString:@"nsStrength"]) [(id<HushPrivate>)nightShift setStrength:(float)(v / 100) commit:YES];
        else if ([key isEqualToString:@"nsOn"]) [(id<HushPrivate>)nightShift setEnabled:v != 0];
        else if ([key isEqualToString:@"trueTone"]) [(id<HushPrivate>)trueTone setEnabled:v != 0];
        else if ([key isEqualToString:@"keyLight"]) { if (keyLight) [(id<HushPrivate>)keyLight setBrightness:(float)(v / 100) forKeyboard:keyID]; }
        else if ([key isEqualToString:@"login"]) {
            if (@available(macOS 13.0, *)) {
                NSError *err = nil;
                if (v != 0) [[SMAppService mainAppService] registerAndReturnError:&err]; else [[SMAppService mainAppService] unregisterAndReturnError:&err];
                if (err) NSLog(@"Hush: login item: %@", err);
            }
        }
    } @catch (NSException *e) { NSLog(@"Hush: write %@: %@", key, e); }
}

// ---------------------------------------------------------------- small views and windows
@interface HushPanel : NSPanel @end
@implementation HushPanel
- (BOOL)canBecomeKeyWindow { return YES; }
@end

@interface HushWeb : WKWebView @end
@implementation HushWeb
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
@end

@interface HushDrag : NSView   // sits over the title so the panel can be moved
@property (copy) void (^onDouble)(void);
@property (copy) BOOL (^onDrag)(void);    // return NO to refuse
@property (copy) void (^onDrop)(void);
@end
@implementation HushDrag { NSPoint start, origin; BOOL ready, moved; }
// Moves the window itself rather than handing the drag to macOS, which does not report the moment you let go.
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)mouseDown:(NSEvent *)e {
    ready = moved = NO;
    if (e.clickCount == 2 && self.onDouble) { self.onDouble(); return; }
    start = [NSEvent mouseLocation]; origin = self.window.frame.origin; ready = YES;
}
- (void)mouseDragged:(NSEvent *)e {
    if (!ready) return;
    NSPoint p = [NSEvent mouseLocation];
    if (!moved) {
        if (hypot(p.x - start.x, p.y - start.y) < 3) return;   // a click is not a move
        if (self.onDrag && !self.onDrag()) { ready = NO; return; }
        moved = YES;
    }
    [self.window setFrameOrigin:NSMakePoint(origin.x + p.x - start.x, origin.y + p.y - start.y)];
}
- (void)mouseUp:(NSEvent *)e {
    BOOL done = moved; ready = moved = NO;
    if (done && self.onDrop) self.onDrop();
}
@end

@interface HushRest : NSView
@property (copy) void (^onSkip)(void);
@end
@implementation HushRest
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)mouseDown:(NSEvent *)e { if (self.onSkip) self.onSkip(); }
- (void)keyDown:(NSEvent *)e { if (e.keyCode == 53 && self.onSkip) self.onSkip(); }
@end

static NSString *JSONText(id o) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:o options:0 error:nil];
    return d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : @"{}";
}
static CGDirectDisplayID ScreenID(NSScreen *s) { return [[[s deviceDescription] objectForKey:@"NSScreenNumber"] unsignedIntValue]; }

static NSWindow *Overlay(NSScreen *s, NSInteger level) {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:s.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    w.releasedWhenClosed = NO; w.opaque = NO; w.hasShadow = NO; w.backgroundColor = [NSColor clearColor];
    w.ignoresMouseEvents = YES; w.level = level;
    w.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorIgnoresCycle;
    [w setFrame:s.frame display:NO];
    return w;
}

// ---------------------------------------------------------------- app
@interface Hush : NSObject <NSApplicationDelegate, WKScriptMessageHandler, NSWindowDelegate>
@end

static Hush *hush;
static OSStatus HotKey(EventHandlerCallRef next, EventRef ev, void *ctx);

@implementation Hush {
    JSContext *js;
    NSStatusItem *item;
    HushPanel *panel;
    HushWeb *web, *cardWeb;
    HushPanel *cardWin;                                 // the quote card
    BOOL cardReady, cardTop, cardBig, moving; NSString *cardSize;
    HushPanel *dragged;                                 // the window you are dragging right now
    NSArray *refused; NSTimeInterval refusedAt;         // where the last drop was pushed away from
    NSTimer *placeTimer; HushDrag *panelDrag;
    NSTimer *ticker, *focusTimer, *sysTimer, *restTimer;
    NSMutableDictionary *baseTables;                    // display id -> the calibration that was there before Hush
    NSMutableDictionary *filterWins, *focusWins;        // display id -> window
    NSMutableArray *restWins, *restLabels;
    NSString *focusMode; double focusStrength, focusSize;
    NSPoint lastMouse; NSRect lastFront; int focusFrame;
    BOOL webReady, pinned, mini, grayByUs, darkByUs; int restLeft;
    double scrollSum; NSTimeInterval closedAt;
    NSURL *savePath;
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    baseTables = [NSMutableDictionary dictionary]; filterWins = [NSMutableDictionary dictionary]; focusWins = [NSMutableDictionary dictionary];
    restWins = [NSMutableArray array]; restLabels = [NSMutableArray array]; focusMode = @"off";
    LoadSystemControls();
    CGDisplayRestoreColorSyncSettings();
    NSUserDefaults *owed = [NSUserDefaults standardUserDefaults];
    if ([owed boolForKey:@"gray"] && pSetGray) { pSetGray(false); [self owe:@"gray" to:NO]; }
    darkByUs = [owed boolForKey:@"dark"];

    NSURL *sup = [[[NSFileManager defaultManager] URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask] firstObject];
    NSURL *dir = [sup URLByAppendingPathComponent:@"Hush"];
    [[NSFileManager defaultManager] createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    savePath = [dir URLByAppendingPathComponent:@"settings.json"];

    js = [[JSContext alloc] init];
    js.exceptionHandler = ^(JSContext *c, JSValue *e) { NSLog(@"Hush engine: %@", [e toString]); };
    NSString *src = [NSString stringWithContentsOfURL:[[NSBundle mainBundle] URLForResource:@"engine" withExtension:@"js"] encoding:NSUTF8StringEncoding error:nil];
    if (!src) { NSLog(@"Hush: engine.js is missing"); [NSApp terminate:nil]; return; }
    NSString *quotes = [NSString stringWithContentsOfURL:[[NSBundle mainBundle] URLForResource:@"quotes" withExtension:@"js"] encoding:NSUTF8StringEncoding error:nil];
    if (quotes) [js evaluateScript:quotes];
    [js evaluateScript:src];
    NSString *saved = [NSString stringWithContentsOfURL:savePath encoding:NSUTF8StringEncoding error:nil];
    [js[@"E"][@"init"] callWithArguments:@[saved ?: @""]];

    [self buildStatusItem]; [self buildPanel]; [self buildHotKeys];

    NSNotificationCenter *c = [NSNotificationCenter defaultCenter], *w = [[NSWorkspace sharedWorkspace] notificationCenter];
    [c addObserver:self selector:@selector(screensChanged) name:NSApplicationDidChangeScreenParametersNotification object:nil];
    [w addObserver:self selector:@selector(frontChanged:) name:NSWorkspaceDidActivateApplicationNotification object:nil];
    [w addObserver:self selector:@selector(woke) name:NSWorkspaceScreensDidWakeNotification object:nil];

    [self cmd:@"sys" args:ReadSystem()];
    [self cmd:@"caps" args:@{ @"gray": @((BOOL)(pSetGray && pGetGray)) }];
    [self sendDisplays];
    [self sendFront:[[NSWorkspace sharedWorkspace] frontmostApplication]];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [self showPanel]; });
}

- (void)applicationWillTerminate:(NSNotification *)n {
    if (grayByUs && pSetGray) { pSetGray(false); [self owe:@"gray" to:NO]; }
    CGDisplayRestoreColorSyncSettings();
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)a hasVisibleWindows:(BOOL)v { [self showPanel]; return NO; }

// hush://scene/relief  hush://off  hush://on  hush://break  (for the Shortcuts app, Focus automations, Terminal)
- (void)application:(NSApplication *)a openURLs:(NSArray<NSURL *> *)urls {
    for (NSURL *u in urls) {
        NSString *h = [u.host lowercaseString], *p = u.path.length > 1 ? [u.path substringFromIndex:1] : @"";
        if ([h isEqualToString:@"scene"]) [self cmd:@"scene" args:@{ @"id": p }];
        else if ([h isEqualToString:@"on"] || [h isEqualToString:@"off"]) [self cmd:@"on" args:@{ @"value": @([h isEqualToString:@"on"]) }];
        else if ([h isEqualToString:@"break"]) [self cmd:@"breakNow" args:@{}];
        else if ([h isEqualToString:@"quit"]) [self cmd:@"quit" args:@{}];
    }
}

// ---------------------------------------------------------------- engine
- (void)cmd:(NSString *)name args:(NSDictionary *)args {
    if (!js) return;
    [js[@"E"][@"cmd"] callWithArguments:@[name, JSONText(args ?: @{})]];
    [self tick];
}

- (void)tick {
    [ticker invalidate]; ticker = nil;
    double idle = CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState, kCGAnyInputEventType);
    NSString *out = [[js[@"E"][@"step"] callWithArguments:@[@(idle)]] toString];
    NSDictionary *r = [NSJSONSerialization JSONObjectWithData:[out dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    double next = 1;
    if ([r isKindOfClass:[NSDictionary class]]) {
        for (NSDictionary *a in r[@"actions"]) [self perform:a];
        if (r[@"view"]) [self pushView:r[@"view"]];
        if (r[@"card"] && cardReady) [cardWeb evaluateJavaScript:[NSString stringWithFormat:@"card(%@)", JSONText(r[@"card"])] completionHandler:nil];
        next = MAX(0.016, [r[@"next"] doubleValue] / 1000);
    }
    [ticker invalidate];
    ticker = [NSTimer timerWithTimeInterval:next target:self selector:@selector(tick) userInfo:nil repeats:NO];
    if (next > 0.5) ticker.tolerance = 0.2;
    [[NSRunLoop mainRunLoop] addTimer:ticker forMode:NSRunLoopCommonModes];
}

- (void)pushView:(NSDictionary *)v {
    BOOL on = [v[@"on"] boolValue];
    item.button.appearsDisabled = !on;
    if (webReady) [web evaluateJavaScript:[NSString stringWithFormat:@"ui(%@)", JSONText(v)] completionHandler:nil];
}

- (void)perform:(NSDictionary *)a {
    NSString *op = a[@"op"];
    if ([op isEqualToString:@"gamma"]) {
        if ([a[@"reset"] boolValue]) { [self hideFilters]; [self restoreTables]; }
        for (NSNumber *d in a[@"ids"]) [self setTable:d r:a[@"r"] g:a[@"g"] b:a[@"b"]];
    } else if ([op isEqualToString:@"overlay"]) {
        if ([a[@"reset"] boolValue]) { [self restoreTables]; [self hideFilters]; }
        [self showFilter:a[@"color"] on:a[@"ids"]];
    } else if ([op isEqualToString:@"restore"]) { [self hideFilters]; [self restoreTables]; }
    else if ([op isEqualToString:@"focus"]) { focusMode = a[@"mode"]; focusStrength = [a[@"strength"] doubleValue]; focusSize = [a[@"size"] doubleValue]; [self setupFocus]; }
    else if ([op isEqualToString:@"dark"]) [self sceneDark:a[@"on"]];
    else if ([op isEqualToString:@"bright"]) WriteSystem(@"brightness", [a[@"value"] doubleValue]);
    else if ([op isEqualToString:@"system"]) { if ([a[@"key"] isEqualToString:@"dark"]) [self owe:@"dark" to:(darkByUs = NO)]; WriteSystem(a[@"key"], [a[@"value"] doubleValue]); }
    else if ([op isEqualToString:@"gray"]) {
        if (pSetGray && pGetGray) {
            BOOL on = [a[@"on"] boolValue];
            if (on && !pGetGray()) { pSetGray(true); [self owe:@"gray" to:(grayByUs = YES)]; }
            else if (!on && grayByUs) { pSetGray(false); [self owe:@"gray" to:(grayByUs = NO)]; }
        }
    }
    else if ([op isEqualToString:@"break"]) [self startRest:[a[@"secs"] intValue]];
    else if ([op isEqualToString:@"panel"]) {
        BOOL pin = [a[@"pinned"] boolValue], fresh = pin && !pinned && panel.visible;
        pinned = pin; mini = [a[@"mini"] boolValue]; [self layoutPanel];
        if (fresh) [self rememberSpot:panel];   // pin it where it is now
        if (pinned && panel.visible) [self placePanel];
    }
    else if ([op isEqualToString:@"card"]) [self showCard:[a[@"on"] boolValue] size:a[@"size"] top:[a[@"top"] boolValue]];
    else if ([op isEqualToString:@"save"]) [(NSString *)a[@"json"] writeToURL:savePath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    else if ([op isEqualToString:@"quit"]) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.7 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [NSApp terminate:nil]; });
}

// remembered on disk, so a crash can never leave the Mac stuck in greyscale or dark mode
- (void)owe:(NSString *)k to:(BOOL)v { [[NSUserDefaults standardUserDefaults] setBool:v forKey:k]; }
- (void)sceneDark:(id)want {   // null: put light mode back, but only if a scene was what turned it off
    if (!pGetDark || !pSetDark) return;
    if (![want isKindOfClass:[NSNumber class]]) { if (darkByUs) { pSetDark(false); [self owe:@"dark" to:(darkByUs = NO)]; } return; }
    BOOL on = [want boolValue], was = pGetDark();
    if (on != was) { pSetDark(on); darkByUs = on; } else if (!on) darkByUs = NO;
    [self owe:@"dark" to:darkByUs];
}

// ---------------------------------------------------------------- colour tables
- (void)captureBase:(CGDirectDisplayID)d {
    if (baseTables[@(d)]) return;
    CGGammaValue r[256], g[256], b[256]; uint32_t n = 0;
    if (CGGetDisplayTransferByTable(d, 256, r, g, b, &n) != kCGErrorSuccess || n != 256)
        for (int i = 0; i < 256; i++) r[i] = g[i] = b[i] = i / 255.0f;
    NSMutableData *m = [NSMutableData data];
    [m appendBytes:r length:sizeof r]; [m appendBytes:g length:sizeof g]; [m appendBytes:b length:sizeof b];
    baseTables[@(d)] = m;
}
- (void)setTable:(NSNumber *)d r:(NSArray *)r g:(NSArray *)g b:(NSArray *)b {
    NSData *base = baseTables[d]; if (!base) return;
    const float *bt = [base bytes]; NSArray *ch[3] = { r, g, b }; CGGammaValue out[3][256];
    for (int c = 0; c < 3; c++) for (int i = 0; i < 256; i++) {   // our curve first, then the display's own calibration
        double x = MAX(0, MIN(1, [ch[c][i] doubleValue])) * 255; int k = (int)x; double f = x - k;
        double lo = bt[c * 256 + k], hi = bt[c * 256 + MIN(255, k + 1)];
        out[c][i] = (CGGammaValue)(lo + (hi - lo) * f);
    }
    CGSetDisplayTransferByTable([d unsignedIntValue], 256, out[0], out[1], out[2]);
}
- (void)restoreTables {
    for (NSNumber *d in baseTables) { const float *t = [baseTables[d] bytes]; CGSetDisplayTransferByTable([d unsignedIntValue], 256, t, t + 256, t + 512); }
}

// ---------------------------------------------------------------- tint overlay (fallback method)
- (void)hideFilters { for (NSNumber *k in filterWins) [filterWins[k] orderOut:nil]; }
- (void)showFilter:(id)color on:(NSArray *)ids {
    if (![color isKindOfClass:[NSDictionary class]]) { [self hideFilters]; return; }
    NSColor *c = [NSColor colorWithSRGBRed:[color[@"r"] doubleValue] green:[color[@"g"] doubleValue] blue:[color[@"b"] doubleValue] alpha:[color[@"a"] doubleValue]];
    for (NSScreen *s in [NSScreen screens]) {
        NSNumber *k = @(ScreenID(s)); if (![ids containsObject:k]) continue;
        NSWindow *w = filterWins[k];
        if (!w) { w = Overlay(s, NSStatusWindowLevel + 2); filterWins[k] = w; }
        w.backgroundColor = c; if (!w.visible) [w orderFrontRegardless];
    }
}

// ---------------------------------------------------------------- focus modes
- (void)setupFocus {
    [focusTimer invalidate]; focusTimer = nil;
    for (NSNumber *k in focusWins) [focusWins[k] orderOut:nil];
    [focusWins removeAllObjects];
    if ([focusMode isEqualToString:@"off"]) return;
    for (NSScreen *s in [NSScreen screens]) {
        NSWindow *w = Overlay(s, NSStatusWindowLevel);
        NSView *v = w.contentView; v.wantsLayer = YES;
        CALayer *l;
        if ([focusMode isEqualToString:@"window"]) {
            CAShapeLayer *sh = [CAShapeLayer layer]; sh.fillRule = kCAFillRuleEvenOdd; sh.fillColor = [[NSColor colorWithWhite:0 alpha:focusStrength] CGColor]; l = sh;
        } else {
            CAGradientLayer *g = [CAGradientLayer layer];
            id dark = (__bridge id)[[NSColor colorWithWhite:0 alpha:focusStrength] CGColor], none = (__bridge id)[[NSColor colorWithWhite:0 alpha:0] CGColor];
            if ([focusMode isEqualToString:@"spot"]) { g.type = kCAGradientLayerRadial; g.colors = @[none, none, dark]; g.locations = @[@0, @0.7, @1]; }
            else { g.colors = @[dark, dark, none, none, dark, dark]; g.startPoint = CGPointMake(0.5, 0); g.endPoint = CGPointMake(0.5, 1); }
            l = g;
        }
        l.frame = CGRectMake(0, 0, s.frame.size.width, s.frame.size.height);
        [v.layer addSublayer:l];
        focusWins[@(ScreenID(s))] = w; [w orderFrontRegardless];
    }
    lastMouse = NSMakePoint(-1, -1); lastFront = NSMakeRect(-1, -1, 0, 0); focusFrame = 0;
    focusTimer = [NSTimer timerWithTimeInterval:([focusMode isEqualToString:@"window"] ? 0.12 : 1.0 / 60) target:self selector:@selector(moveFocus) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:focusTimer forMode:NSRunLoopCommonModes];
    [self moveFocus];
}

- (NSRect)frontWindow {
    pid_t pid = [[[NSWorkspace sharedWorkspace] frontmostApplication] processIdentifier];
    NSArray *list = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    for (NSDictionary *w in list) {
        if ([w[(__bridge NSString *)kCGWindowOwnerPID] intValue] != pid || [w[(__bridge NSString *)kCGWindowLayer] intValue] != 0) continue;
        CGRect r;
        if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(__bridge NSString *)kCGWindowBounds], &r) || r.size.width < 80 || r.size.height < 60) continue;
        double top = [[[NSScreen screens] firstObject] frame].size.height;   // CG counts from the top, AppKit from the bottom
        return NSMakeRect(r.origin.x, top - r.origin.y - r.size.height, r.size.width, r.size.height);
    }
    return NSZeroRect;
}

- (void)moveFocus {
    BOOL win = [focusMode isEqualToString:@"window"], spot = [focusMode isEqualToString:@"spot"];
    NSPoint m = [NSEvent mouseLocation]; NSRect fr = NSZeroRect;
    if (win) { fr = [self frontWindow]; if (NSEqualRects(fr, lastFront)) return; lastFront = fr; }
    else { if (NSEqualPoints(m, lastMouse)) return; lastMouse = m; }
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    for (NSNumber *k in focusWins) {
        NSWindow *w = focusWins[k]; NSRect f = w.frame; CALayer *l = [w.contentView.layer.sublayers lastObject];
        double H = f.size.height, W = f.size.width, x = m.x - f.origin.x, y = m.y - f.origin.y;
        if (win) {
            CGMutablePathRef p = CGPathCreateMutable(); CGPathAddRect(p, NULL, CGRectMake(0, 0, W, H));
            CGRect hole = CGRectIntersection(CGRectMake(fr.origin.x - f.origin.x, fr.origin.y - f.origin.y, fr.size.width, fr.size.height), CGRectMake(0, 0, W, H));
            if (!CGRectIsEmpty(hole) && hole.size.width > 30 && hole.size.height > 30) CGPathAddRoundedRect(p, NULL, hole, 11, 11);
            ((CAShapeLayer *)l).path = p; CGPathRelease(p);
        } else if (spot) {
            double rad = 90 + focusSize * 420; CAGradientLayer *g = (CAGradientLayer *)l;
            g.startPoint = CGPointMake(x / W, y / H); g.endPoint = CGPointMake((x + rad) / W, (y + rad) / H);
        } else {
            double half = 14 + focusSize * 150, soft = 26; BOOL here = NSPointInRect(m, f);
            double c = here ? y : -4000;
            double v[4] = { c - half - soft, c - half, c + half, c + half + soft }; NSMutableArray *loc = [NSMutableArray arrayWithObject:@0];
            for (int i = 0; i < 4; i++) [loc addObject:@(MAX(0, MIN(1, v[i] / H)))];
            [loc addObject:@1]; ((CAGradientLayer *)l).locations = loc;
        }
    }
    [CATransaction commit];
}

// ---------------------------------------------------------------- eye break
- (NSTextField *)label:(NSString *)s size:(double)z color:(NSColor *)c in:(NSView *)v y:(double)y {
    NSTextField *t = [[NSTextField alloc] initWithFrame:NSMakeRect(0, y, v.bounds.size.width, z * 1.5)];
    t.stringValue = s; t.font = [NSFont systemFontOfSize:z weight:NSFontWeightLight]; t.textColor = c; t.alignment = NSTextAlignmentCenter;
    t.bezeled = NO; t.editable = NO; t.selectable = NO; t.drawsBackground = NO; [v addSubview:t]; return t;
}
- (void)startRest:(int)secs {
    [self clearRest]; restLeft = secs;
    __weak Hush *me = self;
    for (NSScreen *s in [NSScreen screens]) {
        HushPanel *w = [[HushPanel alloc] initWithContentRect:s.frame styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
        w.releasedWhenClosed = NO; w.level = NSScreenSaverWindowLevel; w.hidesOnDeactivate = NO;
        w.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
        w.backgroundColor = [NSColor colorWithSRGBRed:0.085 green:0.07 blue:0.075 alpha:1];
        HushRest *v = [[HushRest alloc] initWithFrame:NSMakeRect(0, 0, s.frame.size.width, s.frame.size.height)];
        v.onSkip = ^{ [me endRest]; };
        w.contentView = v; [w setFrame:s.frame display:NO];
        double mid = s.frame.size.height / 2;
        NSColor *c = [NSColor colorWithSRGBRed:0.62 green:0.52 blue:0.46 alpha:1], *d = [NSColor colorWithSRGBRed:0.42 green:0.36 blue:0.33 alpha:1];
        [self label:@"Look at something far away" size:30 color:c in:v y:mid + 30];
        [restLabels addObject:[self label:[NSString stringWithFormat:@"%d", secs] size:54 color:c in:v y:mid - 65]];
        [self label:@"Click or press Esc to skip" size:13 color:d in:v y:mid - 130];
        w.alphaValue = 0; [w orderFrontRegardless]; [restWins addObject:w];
        if (restWins.count == 1) { [w makeKeyWindow]; [w makeFirstResponder:v]; }
    }
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) { c.duration = 1.6; for (NSWindow *w in self->restWins) [w animator].alphaValue = 1; } completionHandler:nil];
    restTimer = [NSTimer timerWithTimeInterval:1 target:self selector:@selector(restTick) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:restTimer forMode:NSRunLoopCommonModes];
}
- (void)restTick { restLeft--; if (restLeft <= 0) { [self endRest]; return; } for (NSTextField *t in restLabels) t.stringValue = [NSString stringWithFormat:@"%d", restLeft]; }
- (void)clearRest { [restTimer invalidate]; restTimer = nil; for (NSWindow *w in restWins) [w orderOut:nil]; [restWins removeAllObjects]; [restLabels removeAllObjects]; }
- (void)endRest {
    if (!restTimer) return;
    [restTimer invalidate]; restTimer = nil;
    NSArray *wins = [restWins copy]; [restWins removeAllObjects]; [restLabels removeAllObjects];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) { c.duration = 1.4; for (NSWindow *w in wins) [w animator].alphaValue = 0; } completionHandler:^{ for (NSWindow *w in wins) [w orderOut:nil]; }];
    [self cmd:@"breakDone" args:@{}];
}

// ---------------------------------------------------------------- facts for the engine
- (void)sendDisplays {
    NSMutableArray *a = [NSMutableArray array];
    for (NSScreen *s in [NSScreen screens]) {
        CGDirectDisplayID d = ScreenID(s); [self captureBase:d];
        [a addObject:@{ @"id": @(d), @"name": s.localizedName ?: @"Display", @"builtin": @((BOOL)(CGDisplayIsBuiltin(d) != 0)) }];
    }
    [self cmd:@"displays" args:@{ @"list": a }];
}
- (void)screensChanged {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(screensSettled) object:nil];
    [self performSelector:@selector(screensSettled) withObject:nil afterDelay:0.5];
}
- (void)screensSettled { [self hideFilters]; [filterWins removeAllObjects]; [self sendDisplays]; [self placeAll]; [self performSelector:@selector(placeAll) withObject:nil afterDelay:2]; }   // macOS may still be shuffling windows, so look twice
- (void)woke { [self cmd:@"wake" args:@{}]; }
- (void)sendFront:(NSRunningApplication *)a {
    if (!a.bundleIdentifier || [a.bundleIdentifier isEqualToString:[[NSBundle mainBundle] bundleIdentifier]]) return;
    [self cmd:@"front" args:@{ @"bundle": a.bundleIdentifier, @"name": a.localizedName ?: a.bundleIdentifier }];
}
- (void)frontChanged:(NSNotification *)n { [self sendFront:n.userInfo[NSWorkspaceApplicationKey]]; }
- (void)sendApps {
    NSMutableArray *l = [NSMutableArray array];
    for (NSRunningApplication *a in [[NSWorkspace sharedWorkspace] runningApplications])
        if (a.activationPolicy == NSApplicationActivationPolicyRegular && a.bundleIdentifier && a.localizedName) [l addObject:@{ @"bundle": a.bundleIdentifier, @"name": a.localizedName }];
    [l sortUsingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) { return [x[@"name"] localizedCaseInsensitiveCompare:y[@"name"]]; }];
    [self cmd:@"apps" args:@{ @"list": l }];
}
- (void)pollSystem { if (panel.visible) [self cmd:@"sys" args:ReadSystem()]; }

// ---------------------------------------------------------------- menu bar item
- (void)buildStatusItem {
    item = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    NSImage *i = [NSImage imageWithSystemSymbolName:@"sun.haze.fill" accessibilityDescription:@"Hush"];
    if (!i) i = [NSImage imageWithSystemSymbolName:@"moon.fill" accessibilityDescription:@"Hush"];
    if (i) { i.template = YES; item.button.image = i; } else item.button.title = @"Hush";
    item.button.toolTip = @"Hush. Scroll here to dim, right-click for scenes.";
    item.button.target = self; item.button.action = @selector(clicked);
    [item.button sendActionOn:NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp];
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskScrollWheel handler:^NSEvent *(NSEvent *e) {
        if (e.window != self->item.button.window) return e;
        self->scrollSum += e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / 6 : e.scrollingDeltaY * 3;
        int by = (int)self->scrollSum;
        if (by) { self->scrollSum -= by; [self cmd:@"nudge" args:@{ @"key": @"dim", @"by": @(by) }]; }
        return nil;
    }];
}
- (void)clicked {
    NSEvent *e = [NSApp currentEvent];
    if (e.type == NSEventTypeRightMouseUp || (e.modifierFlags & NSEventModifierFlagControl)) { [self showMenu]; return; }
    // the click that opens us also closes an open panel, so a panel that closed a moment ago stays closed
    if (panel.visible) [panel orderOut:nil];
    else if ([NSDate timeIntervalSinceReferenceDate] - closedAt > 0.25) [self showPanel];
}
- (void)showMenu {
    NSMenu *m = [[NSMenu alloc] init];
    NSArray *rows = @[@[@"Relief", @"relief"], @[@"Soft day", @"softday"], @[@"Paper", @"paper"], @[@"Evening", @"evening"], @[@"Late night", @"night"], @[@"Ember", @"ember"]];
    for (NSArray *r in rows) { NSMenuItem *i = [m addItemWithTitle:r[0] action:@selector(menuScene:) keyEquivalent:@""]; i.target = self; i.representedObject = r[1]; }
    [m addItem:[NSMenuItem separatorItem]];
    [m addItemWithTitle:@"Filter on or off" action:@selector(menuToggle) keyEquivalent:@""].target = self;
    [m addItemWithTitle:@"Rest my eyes" action:@selector(menuBreak) keyEquivalent:@""].target = self;
    [m addItem:[NSMenuItem separatorItem]];
    [m addItemWithTitle:@"Quit Hush" action:@selector(menuQuit) keyEquivalent:@""].target = self;
    [m popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, item.button.bounds.size.height + 5) inView:item.button];
}
- (void)menuScene:(NSMenuItem *)i { [self cmd:@"scene" args:@{ @"id": i.representedObject }]; }
- (void)menuToggle { [self cmd:@"on" args:@{}]; }
- (void)menuBreak { [self cmd:@"breakNow" args:@{}]; }
- (void)menuQuit { [self cmd:@"quit" args:@{}]; }

// ---------------------------------------------------------------- panel
// 1 on a 13 inch laptop screen, a little more or less on other screens, and never taller than the screen
- (double)panelScale:(NSScreen *)s {
    NSSize v = s ? s.visibleFrame.size : NSMakeSize(1470, 860);
    double k = MAX(0.8, MIN(1.25, MIN(v.width / 1470, v.height / 860)));
    return MIN(k, (v.height - 16) / (mini ? 244 : 664));
}
- (NSScreen *)iconScreen { return item.button.window.screen ?: [NSScreen mainScreen]; }
- (NSSize)panelSizeOn:(NSScreen *)s { double k = [self panelScale:s]; return NSMakeSize(round(372 * k), round((mini ? 244 : 664) * k)); }
- (void)buildPanel {
    NSSize z = NSMakeSize(372, mini ? 244 : 664);
    panel = [[HushPanel alloc] initWithContentRect:NSMakeRect(0, 0, z.width, z.height) styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
    panel.releasedWhenClosed = NO; panel.opaque = NO; panel.backgroundColor = [NSColor clearColor]; panel.hasShadow = YES; panel.hidesOnDeactivate = NO;
    panel.level = NSStatusWindowLevel + 1; panel.delegate = self; panel.title = @"Hush";
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
    NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, z.width, z.height)];
    root.wantsLayer = YES; root.layer.cornerRadius = 20; root.layer.masksToBounds = YES;
    root.layer.backgroundColor = [[NSColor colorWithSRGBRed:0.153 green:0.137 blue:0.169 alpha:1] CGColor];
    web = [self webIn:root page:@"ui"];
    HushDrag *drag = [[HushDrag alloc] initWithFrame:NSMakeRect(0, z.height - 50, 170, 50)];
    drag.autoresizingMask = NSViewMinYMargin; [root addSubview:drag]; panelDrag = drag;
    __weak Hush *me = self; drag.onDrag = ^BOOL { return [me dragStarted:NO]; }; drag.onDrop = ^{ [me dropped]; };
    panel.contentView = root;
}
- (void)layoutPanel { [self layoutPanelOn:panel.visible ? (panel.screen ?: [self iconScreen]) : pinned ? [self homeFor:panel] : [self iconScreen]]; }
- (void)layoutPanelOn:(NSScreen *)s {
    if (!panel) return;
    double k = [self panelScale:s]; NSSize z = [self panelSizeOn:s]; NSRect f = panel.frame;
    if (fabs(web.pageZoom - k) > 0.001) web.pageZoom = k;
    if (!NSEqualSizes(f.size, z)) [self move:panel to:NSMakeRect(f.origin.x, NSMaxY(f) - z.height, z.width, z.height)];
    panelDrag.frame = NSMakeRect(0, z.height - 50 * k, 170 * k, 50 * k);
}
- (void)showPanel {
    [self layoutPanel];
    if (pinned && [self spotFor:panel on:[self homeFor:panel]]) [self placePanel];
    else if (!pinned || !panel.visible) {
        NSRect b = item.button.window.frame, f = panel.frame; NSRect v = [self iconScreen].visibleFrame;
        double x = MAX(NSMinX(v) + 8, MIN(NSMidX(b) - f.size.width / 2, NSMaxX(v) - f.size.width - 8));
        [self move:panel to:NSMakeRect(x, NSMaxY(v) - f.size.height - 6, f.size.width, f.size.height)];
        if (pinned) { [self rememberSpot:panel]; [self placePanel]; }
    }
    [panel makeKeyAndOrderFront:nil]; [panel orderFrontRegardless];
    [self sendApps]; [self pollSystem];
    [sysTimer invalidate]; sysTimer = [NSTimer scheduledTimerWithTimeInterval:3 target:self selector:@selector(pollSystem) userInfo:nil repeats:YES];
}
- (void)windowDidResignKey:(NSNotification *)n {
    if (pinned || n.object != panel) return;
    [panel orderOut:nil]; closedAt = [NSDate timeIntervalSinceReferenceDate]; [sysTimer invalidate]; sysTimer = nil;
    [self cmd:@"compare" args:@{ @"value": @NO }];
}

- (void)userContentController:(WKUserContentController *)u didReceiveScriptMessage:(WKScriptMessage *)m {
    NSDictionary *b = m.body; if (![b isKindOfClass:[NSDictionary class]]) return;
    NSString *c = b[@"cmd"];
    if ([c isEqualToString:@"cardReady"]) { cardReady = YES; [self cmd:@"cardRefresh" args:@{}]; }
    else if ([c isEqualToString:@"ready"]) { webReady = YES; [self cmd:@"refresh" args:@{}]; }
    else if ([c isEqualToString:@"close"]) { [panel orderOut:nil]; }
    else if ([c isEqualToString:@"displaySettings"]) [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.Displays-Settings.extension"]];
    else if ([c isKindOfClass:[NSString class]]) [self cmd:c args:[b[@"args"] isKindOfClass:[NSDictionary class]] ? b[@"args"] : @{}];
}

// ---------------------------------------------------------------- quote card
- (HushWeb *)webIn:(NSView *)root page:(NSString *)name {
    WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
    [cfg.userContentController addScriptMessageHandler:self name:@"hush"];
    HushWeb *w = [[HushWeb alloc] initWithFrame:root.bounds configuration:cfg];
    w.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    @try { [w setValue:@NO forKey:@"drawsBackground"]; } @catch (NSException *e) {}   // no white flash while loading
    [root addSubview:w];
    NSURL *page = [[NSBundle mainBundle] URLForResource:name withExtension:@"html"];
    if (page) [w loadFileURL:page allowingReadAccessToURL:[page URLByDeletingLastPathComponent]];
    return w;
}
- (NSSize)cardSizeOn:(NSScreen *)s {   // a share of the screen it is on
    NSSize v = s.visibleFrame.size;
    double w = v.width * ([cardSize isEqualToString:@"s"] ? 0.22 : [cardSize isEqualToString:@"l"] ? 0.42 : 0.30);
    w = round(MAX(320, MIN(w, MIN(1200, v.height * 0.95))));
    return NSMakeSize(w, round(w * 0.625));
}
// just above the desktop icons, so it stays behind every window
- (NSInteger)cardLevel { return cardTop ? NSFloatingWindowLevel : CGWindowLevelForKey(kCGDesktopIconWindowLevelKey) + 1; }
- (void)showCard:(BOOL)on size:(NSString *)size top:(BOOL)top {
    cardSize = size; cardTop = top;
    if (!on) { if (cardBig) [self toggleCardBig]; [cardWin orderOut:nil]; return; }
    if (!cardWin) {
        [self adoptOldSpot];
        NSSize z = [self cardSizeOn:[self homeFor:nil]];
        cardWin = [[HushPanel alloc] initWithContentRect:NSMakeRect(0, 0, z.width, z.height) styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
        cardWin.releasedWhenClosed = NO; cardWin.opaque = NO; cardWin.backgroundColor = [NSColor clearColor]; cardWin.hasShadow = YES; cardWin.hidesOnDeactivate = NO;
        cardWin.title = @"Hush quotes"; cardWin.delegate = self;
        NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, z.width, z.height)];
        root.wantsLayer = YES; root.layer.cornerRadius = 16; root.layer.masksToBounds = YES;
        root.layer.backgroundColor = [[NSColor colorWithSRGBRed:0.114 green:0.102 blue:0.125 alpha:1] CGColor];
        cardWeb = [self webIn:root page:@"card"];
        HushDrag *drag = [[HushDrag alloc] initWithFrame:NSMakeRect(0, 44, z.width, z.height - 44)];   // everything above the button bar
        drag.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable; [root addSubview:drag];
        __weak Hush *me = self; drag.onDouble = ^{ [me toggleCardBig]; }; drag.onDrag = ^BOOL { return [me dragStarted:YES]; }; drag.onDrop = ^{ [me dropped]; };
        cardWin.contentView = root;
        placeTimer = [NSTimer scheduledTimerWithTimeInterval:5 target:self selector:@selector(placeAll) userInfo:nil repeats:YES];   // widgets come and go
        placeTimer.tolerance = 2;
        // letting go of the mouse elsewhere may have dropped a widget on the card (mouse events need no permission)
        [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskLeftMouseUp handler:^(NSEvent *e) { [me placeSoon:0.05]; [me performSelector:@selector(placeAll) withObject:nil afterDelay:0.6]; }];
    }
    cardWin.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
    if (!cardBig) { cardWin.level = [self cardLevel]; [self placeCard]; }
    if (!cardWin.visible) [cardWin orderFrontRegardless];
}
- (void)toggleCardBig {
    cardBig = !cardBig;
    cardWin.contentView.layer.cornerRadius = cardBig ? 0 : 16;
    if (cardBig) { cardWin.level = NSStatusWindowLevel; [self move:cardWin to:(cardWin.screen ?: [NSScreen mainScreen]).frame]; }
    else { cardWin.level = [self cardLevel]; [self placeCard]; }
}

// ---------------------------------------------------------------- where windows go
// Each display remembers its own spot, as a fraction of the free space, so it survives a change of size or resolution.
- (NSString *)keyOf:(NSScreen *)s {
    CGDirectDisplayID d = ScreenID(s);
    return [NSString stringWithFormat:@"%u-%u-%u", CGDisplayVendorNumber(d), CGDisplayModelNumber(d), CGDisplaySerialNumber(d)];
}
- (NSString *)kindOf:(NSWindow *)w { return w && w == panel ? @"panel" : @"card"; }
- (NSScreen *)homeFor:(NSWindow *)w {   // the display you last put it on, or the main one while that is unplugged
    NSString *k = [[NSUserDefaults standardUserDefaults] stringForKey:[@"home." stringByAppendingString:[self kindOf:w]]];
    for (NSScreen *s in [NSScreen screens]) if ([[self keyOf:s] isEqualToString:k]) return s;
    return w && w == panel ? [self iconScreen] : [[NSScreen screens] firstObject];
}
- (NSArray *)spotFor:(NSWindow *)w on:(NSScreen *)s {
    NSArray *a = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:[@"spots." stringByAppendingString:[self kindOf:w]]] objectForKey:[self keyOf:s]];
    return [a isKindOfClass:[NSArray class]] && a.count == 2 ? a : nil;
}
- (void)saveSpot:(NSRect)f kind:(NSString *)kind on:(NSScreen *)s {
    NSRect v = s.visibleFrame; NSUserDefaults *u = [NSUserDefaults standardUserDefaults];
    double fx = (f.origin.x - v.origin.x) / MAX(1, v.size.width - f.size.width), fy = (f.origin.y - v.origin.y) / MAX(1, v.size.height - f.size.height);
    NSString *key = [@"spots." stringByAppendingString:kind];
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithDictionary:[u dictionaryForKey:key] ?: @{}];
    d[[self keyOf:s]] = @[@(MAX(0, MIN(1, fx))), @(MAX(0, MIN(1, fy)))];
    [u setObject:d forKey:key]; [u setObject:[self keyOf:s] forKey:[@"home." stringByAppendingString:kind]];
}
- (void)rememberSpot:(NSWindow *)w {
    NSScreen *s = w.screen ?: [NSScreen mainScreen];
    [self saveSpot:w.frame kind:[self kindOf:w] on:s]; [self allow:[self parse:@"touching" with:@{ @"r": [self list:w.frame], @"avoid": [self widgetsAnd:w] }] for:w on:s];
}
- (void)adoptOldSpot {   // version 1.0 kept one top left corner for all displays
    NSUserDefaults *u = [NSUserDefaults standardUserDefaults]; NSString *old = [u stringForKey:@"cardSpot"]; if (!old) return;
    NSPoint p = NSPointFromString(old);
    for (NSScreen *s in [NSScreen screens]) if (NSPointInRect(p, s.frame)) { NSSize z = [self cardSizeOn:s]; [self saveSpot:NSMakeRect(p.x, p.y - z.height, z.width, z.height) kind:@"card" on:s]; break; }
    [u removeObjectForKey:@"cardSpot"];
}

// Desktop widgets are ordinary windows below level 0. Only their owner, level and frame are read, which needs no permission.
- (NSArray *)widgetFrames {
    NSMutableArray *out = [NSMutableArray array]; pid_t mine = [[NSProcessInfo processInfo] processIdentifier];
    double top = [[[NSScreen screens] firstObject] frame].size.height;
    NSArray *list = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID));
    for (NSDictionary *w in list) {
        CGRect r;
        if ([w[(__bridge NSString *)kCGWindowLayer] intValue] >= 0 || [w[(__bridge NSString *)kCGWindowOwnerPID] intValue] == mine) continue;
        if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(__bridge NSString *)kCGWindowBounds], &r) || r.size.width < 60 || r.size.height < 60) continue;
        if (w[(__bridge NSString *)kCGWindowAlpha] && [w[(__bridge NSString *)kCGWindowAlpha] doubleValue] < 0.05) continue;
        NSString *app = [[NSRunningApplication runningApplicationWithProcessIdentifier:[w[(__bridge NSString *)kCGWindowOwnerPID] intValue]] bundleIdentifier];
        if ([@[@"com.apple.finder", @"com.apple.dock", @"com.apple.WindowManager", @"com.apple.wallpaper.agent", @"com.apple.controlcenter", @"com.apple.systemuiserver"] containsObject:app ?: @""]) continue;   // desktop, Stage Manager and menu bar helpers
        NSRect a = NSMakeRect(r.origin.x, top - r.origin.y - r.size.height, r.size.width, r.size.height); BOOL backdrop = NO;
        for (NSScreen *s in [NSScreen screens]) if (NSIntersectsRect(a, s.frame) && (a.size.width > s.frame.size.width * 0.8 || a.size.height > s.frame.size.height * 0.8)) backdrop = YES;   // wallpaper or an invisible strip, no widget is this big
        if (!backdrop) [out addObject:@[@(a.origin.x), @(a.origin.y), @(a.size.width), @(a.size.height)]];
    }
    return out;
}
- (NSDictionary *)query:(NSSize)z min:(double)minW window:(NSWindow *)w on:(NSScreen *)s {
    return @{ @"v": [self list:s.visibleFrame], @"w": @(z.width), @"h": @(z.height), @"min": @(minW), @"avoid": [self widgetsAnd:w], @"allow": [self allowedFor:w on:s],
              @"spot": [self spotFor:w on:s] ?: (w == panel ? @[@0.98, @0.98] : @[@0.02, @0.96]) };
}
- (NSRect)rect:(NSArray *)a { return NSMakeRect([a[0] doubleValue], [a[1] doubleValue], [a[2] doubleValue], [a[3] doubleValue]); }
- (NSRect)fit:(NSSize)z min:(double)minW window:(NSWindow *)w on:(NSScreen *)s {
    NSArray *a = [self parse:@"fit" with:[self query:z min:minW window:w on:s]]; NSRect v = s.visibleFrame;
    return [a isKindOfClass:[NSArray class]] && a.count == 4 ? [self rect:a] : NSMakeRect(v.origin.x + 12, NSMaxY(v) - z.height - 12, z.width, z.height);
}
- (NSArray *)widgetsAnd:(NSWindow *)w {   // the pinned panel also keeps off the quote card
    NSArray *a = [self widgetFrames]; NSRect c = cardWin.frame;
    return w == panel && cardWin.visible && !cardBig ? [a arrayByAddingObject:@[@(c.origin.x), @(c.origin.y), @(c.size.width), @(c.size.height)]] : a;
}
// Things you dropped the window on, kept per display and relative to it
- (NSArray *)allowedFor:(NSWindow *)w on:(NSScreen *)s {
    NSArray *a = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:[@"allow." stringByAppendingString:[self kindOf:w]]] objectForKey:[self keyOf:s]];
    NSMutableArray *out = [NSMutableArray array];
    for (NSArray *r in a) if (r.count == 4) [out addObject:@[@([r[0] doubleValue] + s.frame.origin.x), @([r[1] doubleValue] + s.frame.origin.y), r[2], r[3]]];
    return out;
}
- (NSArray *)list:(NSRect)r { return @[@(r.origin.x), @(r.origin.y), @(r.size.width), @(r.size.height)]; }
- (id)parse:(NSString *)fn with:(NSDictionary *)q {
    NSString *out = [[js[@"E"][fn] callWithArguments:@[JSONText(q)]] toString];
    return [NSJSONSerialization JSONObjectWithData:[out dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
}
- (void)allow:(id)hits for:(NSWindow *)w on:(NSScreen *)s {
    NSMutableArray *rel = [NSMutableArray array];
    if ([hits isKindOfClass:[NSArray class]]) for (NSArray *r in hits) [rel addObject:@[@([r[0] doubleValue] - s.frame.origin.x), @([r[1] doubleValue] - s.frame.origin.y), r[2], r[3]]];
    NSUserDefaults *u = [NSUserDefaults standardUserDefaults]; NSString *key = [@"allow." stringByAppendingString:[self kindOf:w]];
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithDictionary:[u dictionaryForKey:key] ?: @{}];
    d[[self keyOf:s]] = rel; [u setObject:d forKey:key];
}
- (void)move:(NSWindow *)w to:(NSRect)r { if (NSEqualRects(w.frame, r)) return; moving = YES; [w setFrame:r display:YES]; moving = NO; }
- (void)placeCard {
    if (!cardWin || cardBig || dragged) return;
    NSScreen *s = [self homeFor:cardWin];
    [self move:cardWin to:[self fit:[self cardSizeOn:s] min:280 window:cardWin on:s]];
}
- (void)placePanel {
    if (!panel || !pinned || dragged) return;
    NSScreen *s = [self homeFor:panel]; [self layoutPanelOn:s];
    NSSize z = [self panelSizeOn:s];
    [self move:panel to:[self fit:z min:z.width window:panel on:s]];
}
- (void)placeAll { if (cardWin.visible) [self placeCard]; if (panel.visible && pinned) [self placePanel]; }

- (void)placeSoon:(double)wait {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(placeAll) object:nil];
    [self performSelector:@selector(placeAll) withObject:nil afterDelay:wait];
}
- (BOOL)dragStarted:(BOOL)card { if (card && cardBig) return NO; dragged = card ? cardWin : panel; return YES; }
- (void)dropped {   // runs the moment you let go
    HushPanel *w = dragged; dragged = nil;
    if (!w || (w == panel && !pinned)) return;
    NSPoint m = [NSEvent mouseLocation]; NSScreen *s = w.screen ?: [NSScreen mainScreen];
    for (NSScreen *o in [NSScreen screens]) if (NSPointInRect(m, o.frame)) s = o;   // the screen the pointer is on, not the one with the larger share
    [self saveSpot:w.frame kind:[self kindOf:w] on:s];
    if (w == panel) [self layoutPanelOn:s];
    NSSize z = w == panel ? [self panelSizeOn:s] : [self cardSizeOn:s];
    NSMutableDictionary *q = [[self query:z min:w == panel ? z.width : 280 window:w on:s] mutableCopy];
    if (refused && [NSDate timeIntervalSinceReferenceDate] - refusedAt < 20) q[@"last"] = refused;
    NSDictionary *a = [self parse:@"drop" with:q];
    if (![a isKindOfClass:[NSDictionary class]]) return;
    NSRect to = [self rect:a[@"to"]];
    [self allow:a[@"allow"] for:w on:s];
    refused = [a[@"refused"] isKindOfClass:[NSArray class]] ? a[@"refused"] : nil; refusedAt = [NSDate timeIntervalSinceReferenceDate];
    if (NSEqualSizes(to.size, z)) [self saveSpot:to kind:[self kindOf:w] on:s];
    [self move:w to:to];
    if (w == cardWin && panel.visible && pinned) [self placePanel];
}
- (void)windowDidMove:(NSNotification *)n {   // moved by macOS, not by you or us: put it back once things settle
    if (moving || dragged || cardBig || (n.object == panel && !pinned)) return;
    [self placeSoon:0.4];
}

// ---------------------------------------------------------------- global shortcuts (control + option + command + key)
- (void)buildHotKeys {
    EventTypeSpec t = { kEventClassKeyboard, kEventHotKeyPressed };
    InstallEventHandler(GetApplicationEventTarget(), HotKey, 1, &t, NULL, NULL);
    UInt32 keys[] = { kVK_ANSI_R, kVK_ANSI_O, kVK_ANSI_F, kVK_ANSI_B, kVK_DownArrow, kVK_UpArrow, kVK_LeftArrow, kVK_RightArrow, kVK_ANSI_H, kVK_ANSI_N };
    for (UInt32 i = 0; i < sizeof keys / sizeof *keys; i++) {
        EventHotKeyID hid = { 'HUSH', i }; EventHotKeyRef ref = NULL;
        RegisterEventHotKey(keys[i], cmdKey | optionKey | controlKey, hid, GetApplicationEventTarget(), 0, &ref);
    }
}
- (void)hotKey:(UInt32)i {
    switch (i) {
        case 0: [self cmd:@"scene" args:@{ @"id": @"relief" }]; break;
        case 1: [self cmd:@"on" args:@{}]; break;
        case 2: [self cmd:@"focus" args:@{ @"cycle": @YES }]; break;
        case 3: [self cmd:@"breakNow" args:@{}]; break;
        case 4: [self cmd:@"nudge" args:@{ @"key": @"dim", @"by": @8 }]; break;
        case 5: [self cmd:@"nudge" args:@{ @"key": @"dim", @"by": @-8 }]; break;
        case 6: [self cmd:@"nudge" args:@{ @"key": @"warm", @"by": @-8 }]; break;
        case 7: [self cmd:@"nudge" args:@{ @"key": @"warm", @"by": @8 }]; break;
        case 9: [self cmd:@"quoteNext" args:@{}]; break;
        case 8: if (panel.visible) [panel orderOut:nil]; else [self showPanel]; break;
    }
}
@end

static OSStatus HotKey(EventHandlerCallRef next, EventRef ev, void *ctx) {
    EventHotKeyID hid;
    if (GetEventParameter(ev, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof hid, NULL, &hid) == noErr) [hush hotKey:hid.id];
    return noErr;
}

int main(void) {
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        hush = [[Hush alloc] init]; app.delegate = hush;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [app run];
    }
    return 0;
}
