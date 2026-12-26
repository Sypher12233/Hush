// Hush: native shell. Carries out what engine.js decides and hosts ui.html.
#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#import <JavaScriptCore/JavaScriptCore.h>
#import <QuartzCore/QuartzCore.h>
#import <ServiceManagement/ServiceManagement.h>
#import <Carbon/Carbon.h>
#import <IOKit/IOKitLib.h>
#import <CoreAudio/CoreAudio.h>
#include <dlfcn.h>
#include <spawn.h>
#include <signal.h>
#include <sys/wait.h>
#include "ddc.h"
extern char **environ;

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

static CFTypeRef (*pAVCreate)(CFAllocatorRef, io_service_t);
static IOReturn (*pAVEdid)(CFTypeRef, CFDataRef *);
static IOReturn (*pAVRead)(CFTypeRef, uint32_t, uint32_t, void *, uint32_t);
static IOReturn (*pAVWrite)(CFTypeRef, uint32_t, uint32_t, void *, uint32_t);
static int (*pGetBright)(CGDirectDisplayID, float *);
static int (*pSetBright)(CGDirectDisplayID, float);
static bool (*pCanBright)(CGDirectDisplayID);
static bool (*pGetDark)(void);
static void (*pSetDark)(bool);
static bool (*pGetGray)(void);
static void (*pSetGray)(bool);
static void (*pDockRect)(CGRect *);
static CGPathRef (*pCut)(CGPathRef, CGPathRef, bool), (*pJoin)(CGPathRef, CGPathRef, bool);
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
    *(void **)&pDockRect = dlsym(RTLD_DEFAULT, "CoreDockGetRect");
    *(void **)&pCut = dlsym(RTLD_DEFAULT, "CGPathCreateCopyBySubtractingPath");   // macOS 13 and later
    *(void **)&pJoin = dlsym(RTLD_DEFAULT, "CGPathCreateCopyByUnioningPath");
    dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
    *(void **)&pAVCreate = dlsym(RTLD_DEFAULT, "IOAVServiceCreateWithService");
    *(void **)&pAVEdid = dlsym(RTLD_DEFAULT, "IOAVServiceCopyEDID");
    *(void **)&pAVRead = dlsym(RTLD_DEFAULT, "IOAVServiceReadI2C");
    *(void **)&pAVWrite = dlsym(RTLD_DEFAULT, "IOAVServiceWriteI2C");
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

// ---------------------------------------------------------------- external monitors
// Talking to a monitor is slow (tens of milliseconds) and can fail, so all of this runs on its own queue, never on the main thread.
@interface HushScreen : NSObject
@property CGDirectDisplayID did;
@property (copy) NSString *key, *name, *kind;            // apple: macOS sets the backlight, ddc: we ask the monitor, soft: we dim the picture
@property (strong) id service;
@property (strong) NSMutableDictionary *val, *max;       // percent now, and the monitor's own top value
@end
@implementation HushScreen @end

static NSMutableArray *MonitorServices(void) {           // one entry per connected external monitor: { s: service, e: identity }
    NSMutableArray *out = [NSMutableArray array];
    if (!pAVCreate || !pAVRead || !pAVWrite) return out;
    io_iterator_t it = 0;
    if (IOServiceGetMatchingServices(MACH_PORT_NULL, IOServiceMatching("DCPAVServiceProxy"), &it) != KERN_SUCCESS) return out;
    io_service_t io;
    while ((io = IOIteratorNext(it))) {
        id where = CFBridgingRelease(IORegistryEntrySearchCFProperty(io, kIOServicePlane, CFSTR("Location"), kCFAllocatorDefault, kIORegistryIterateRecursively));
        if ([where isKindOfClass:[NSString class]] && [where isEqualToString:@"External"]) {
            id sv = CFBridgingRelease(pAVCreate(kCFAllocatorDefault, io));
            if (sv) {
                NSMutableDictionary *d = [NSMutableDictionary dictionaryWithObject:sv forKey:@"s"]; CFDataRef e = NULL;
                if (pAVEdid && pAVEdid((__bridge CFTypeRef)sv, &e) == 0 && e) d[@"e"] = CFBridgingRelease(e);
                [out addObject:d];
            }
        }
        IOObjectRelease(io);
    }
    IOObjectRelease(it);
    return out;
}
static BOOL MonitorSet(id sv, int code, int value) {
    BOOL ok = NO;
    for (int i = 0; i < 2; i++) {                        // monitors do drop messages, so everyone sends twice
        uint8_t p[6]; int n = ddc_set(p, (uint8_t)code, (uint16_t)value);
        usleep(10000); if (pAVWrite((__bridge CFTypeRef)sv, DDC_CHIP, DDC_ADDR, p, (uint32_t)n) == 0) ok = YES;
    }
    return ok;
}
static BOOL MonitorGet(id sv, int code, int *value, int *max) {
    for (int i = 0; i < 4; i++) {
        uint8_t p[4], a[11] = {0}; int n = ddc_get(p, (uint8_t)code);
        usleep(10000 + 20000 * i); if (pAVWrite((__bridge CFTypeRef)sv, DDC_CHIP, DDC_ADDR, p, (uint32_t)n) != 0) continue;
        usleep(50000); if (pAVRead((__bridge CFTypeRef)sv, DDC_CHIP, 0, a, sizeof a) != 0) continue;
        if (ddc_parse(a, (uint8_t)code, value, max)) return YES;
    }
    return NO;
}
static int ControlCode(NSString *c) { return [c isEqualToString:@"bright"] ? DDC_BRIGHT : [c isEqualToString:@"contrast"] ? DDC_CONTRAST : DDC_VOLUME; }

// The monitor that sound is playing through, or nil when the Mac can already set that volume itself
static NSString *MonitorSpeaker(void) {
    AudioObjectPropertyAddress a = { kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, 0 };
    AudioDeviceID dev = 0; UInt32 z = sizeof dev, how = 0;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &z, &dev) != 0 || !dev) return nil;
    a.mSelector = kAudioDevicePropertyTransportType; z = sizeof how;
    if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &z, &how) != 0 || (how != kAudioDeviceTransportTypeHDMI && how != kAudioDeviceTransportTypeDisplayPort)) return nil;
    a.mSelector = kAudioDevicePropertyVolumeScalar; a.mScope = kAudioDevicePropertyScopeOutput; Boolean can = 0;
    if (AudioObjectHasProperty(dev, &a) && AudioObjectIsPropertySettable(dev, &a, &can) == 0 && can) return nil;
    a.mSelector = kAudioObjectPropertyName; a.mScope = kAudioObjectPropertyScopeGlobal; CFStringRef name = NULL; z = sizeof name;
    if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &z, &name) != 0 || !name) return @"";
    return CFBridgingRelease(name);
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

// Sixteen steps like the macOS slider, one per key press, with part-filled steps for fine adjustment
@interface HushMeter : NSView
@property (nonatomic) double value;   // 0 to 100
@end
@implementation HushMeter
- (void)setValue:(double)v { _value = v; [self setNeedsDisplay:YES]; }
- (void)drawRect:(NSRect)dirty {
    NSRect b = self.bounds; double gap = 1, w = (b.size.width - 15 * gap) / 16;
    [[NSBezierPath bezierPathWithRoundedRect:b xRadius:b.size.height / 2 yRadius:b.size.height / 2] addClip];
    for (int i = 0; i < 16; i++) {
        double x = i * (w + gap), full = MAX(0, MIN(1, self.value / 100 * 16 - i));
        [[NSColor colorWithSRGBRed:0.90 green:0.82 blue:0.76 alpha:0.24] set]; NSRectFillUsingOperation(NSMakeRect(x, 0, w, b.size.height), NSCompositingOperationSourceOver);
        if (full > 0.01) { [[NSColor colorWithSRGBRed:0.875 green:0.635 blue:0.467 alpha:1] set]; NSRectFill(NSMakeRect(x, 0, w * full, b.size.height)); }
    }
}
@end

static NSString *JSONText(id o) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:o options:0 error:nil];
    return d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : @"{}";
}
static CGDirectDisplayID ScreenID(NSScreen *s) { return [[[s deviceDescription] objectForKey:@"NSScreenNumber"] unsignedIntValue]; }

static void SetPath(CAShapeLayer *l, CGPathRef p) { if (!l.path || !CGPathEqualToPath(l.path, p)) l.path = p; }
// p without the shape, or p with it. Takes over p and hands back a path to release.
static CGPathRef Combine(CGPathRef (*how)(CGPathRef, CGPathRef, bool), CGPathRef p, CGPathRef shape, BOOL evenOdd) {
    CGPathRef r = how ? how(p, shape, evenOdd) : NULL; if (!r) return p;
    CGPathRelease(p); return r;
}
static CGPathRef Rounded(CGRect r, double c) { c = MAX(0, MIN(c, MIN(r.size.width, r.size.height) / 2)); return CGPathCreateWithRoundedRect(r, c, c, NULL); }
// the parts of a that b does not cover, moved so that o is the origin
static void AddWithout(CGMutablePathRef p, NSRect a, NSRect b, NSPoint o) {
    if (a.size.width < 0.5 || a.size.height < 0.5) return;
    NSRect c = NSIntersectionRect(a, b), part[4] = { a };
    int n = 1;
    if (!NSIsEmptyRect(c)) {
        part[0] = NSMakeRect(NSMinX(a), NSMinY(a), NSMinX(c) - NSMinX(a), a.size.height); part[1] = NSMakeRect(NSMaxX(c), NSMinY(a), NSMaxX(a) - NSMaxX(c), a.size.height);
        part[2] = NSMakeRect(NSMinX(c), NSMinY(a), c.size.width, NSMinY(c) - NSMinY(a)); part[3] = NSMakeRect(NSMinX(c), NSMaxY(c), c.size.width, NSMaxY(a) - NSMaxY(c)); n = 4;
    }
    for (int i = 0; i < n; i++) if (part[i].size.width > 0 && part[i].size.height > 0) CGPathAddRect(p, NULL, CGRectOffset(part[i], -o.x, -o.y));
}
static NSWindow *Overlay(NSScreen *s, NSInteger level) {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:s.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    w.releasedWhenClosed = NO; w.opaque = NO; w.hasShadow = NO; w.backgroundColor = [NSColor clearColor];
    w.ignoresMouseEvents = YES; w.level = level;
    w.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorIgnoresCycle;
    [w setFrame:s.frame display:NO];
    return w;
}

// ---------------------------------------------------------------- app
@interface Hush : NSObject <NSApplicationDelegate, WKScriptMessageHandler, WKNavigationDelegate, NSWindowDelegate>
@end

static Hush *hush;
static OSStatus HotKey(EventHandlerCallRef next, EventRef ev, void *ctx);
static CGEventRef KeyTap(CGEventTapProxy proxy, CGEventType type, CGEventRef ev, void *ctx);

@implementation Hush {
    JSContext *js;
    NSStatusItem *item;
    HushPanel *panel;
    HushWeb *web, *cardWeb;
    HushPanel *cardWin;                                 // the quote card
    BOOL cardReady, cardTop, cardBig, moving; NSString *cardSize;
    HushPanel *dragged;                                 // the window you are dragging right now
    NSTimer *placeTimer; HushDrag *panelDrag;
    NSTimer *ticker, *focusTimer, *sysTimer, *restTimer;
    NSMutableDictionary *baseTables;                    // display id -> the calibration that was there before Hush
    NSMutableDictionary *filterWins, *focusWins, *lowWins, *underWins, *backWins, *deskWins;   // display id -> window. lowWins: the same picture as focusWins, but below notifications. Each shows its own part of the screen. underWins: the dark layer right behind the active window. backWins: right above the wallpaper, behind lit Stage Manager apps. deskWins: between the wallpaper and lit widgets
    NSMutableArray *restWins, *restLabels;
    NSString *focusMode, *focusBuilt; double focusStrength, focusSize, aroundK; NSArray *aroundIds; NSNumber *revealed; id focusScroll, focusScrollOwn; double focusSum;
    NSPoint lastMouse; NSInteger stackFront; NSMutableDictionary *stackTries; NSMutableSet *holed;   // holed: displays where macOS does not keep the dark layer in place, so the top layer has a hole instead
    NSNumber *litDock, *litSide, *wideDock, *fadeDock, *fadeSide; NSTimeInterval dockFade, sideFade; NSNumber *litDesk, *fadeDesk; NSTimeInterval deskFade, widgetsAt, askedAt, overviewAt; BOOL overview, wasOver, overDesk; NSInteger mainWin; pid_t mainPid; NSMutableSet *knownWins, *popWins; NSMutableDictionary *parentOf; NSNumber *askDesk; BOOL deskBare; NSArray *widgets; int widgetLevel;   // lit: the screen whose Dock or Stage Manager apps the pointer is on
    BOOL webReady, pinned, mini, grayByUs, darkByUs; int restLeft;
    double scrollSum; NSTimeInterval closedAt;
    NSURL *savePath, *runMark;
    NSMutableArray *screens; dispatch_queue_t ddc; NSMutableDictionary *pending, *mutedAt, *softDim; int scanNo; BOOL flushing;
    BOOL matchAll, oneAtATime; CGDirectDisplayID focusScreen; NSTimeInterval clickedAt; NSTimer *followTimer;   // brightness: all alike, or the screen in use
    BOOL wantKeys, wantDock, wantGuard; CFMachPortRef tap; CFRunLoopSourceRef tapSource; pid_t guardPid; dispatch_source_t termSource; id activity;
    int iconMissing; NSTimeInterval iconRebuilt; id scrollMonitor;
    HushPanel *hud; HushMeter *hudMeter; NSImageView *hudIcon;
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    baseTables = [NSMutableDictionary dictionary]; filterWins = [NSMutableDictionary dictionary]; focusWins = [NSMutableDictionary dictionary]; lowWins = [NSMutableDictionary dictionary]; underWins = [NSMutableDictionary dictionary]; backWins = [NSMutableDictionary dictionary]; deskWins = [NSMutableDictionary dictionary];
    restWins = [NSMutableArray array]; restLabels = [NSMutableArray array]; focusMode = @"off"; aroundK = 1;
    screens = [NSMutableArray array]; pending = [NSMutableDictionary dictionary]; mutedAt = [NSMutableDictionary dictionary]; softDim = [NSMutableDictionary dictionary];
    ddc = dispatch_queue_create("hush.ddc", DISPATCH_QUEUE_SERIAL);
    // stay awake in the background (otherwise macOS slows the timers of apps without a window) and never be closed to save memory
    activity = [[NSProcessInfo processInfo] beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep reason:@"Keeps the screen filter and schedule running"];
    [[NSProcessInfo processInfo] disableAutomaticTermination:@"Menu bar app"];
    signal(SIGTERM, SIG_IGN);   // being asked to stop counts as a normal quit, so the screen is put back first
    termSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(termSource, ^{ [NSApp terminate:nil]; }); dispatch_resume(termSource);
    [self buildMainMenu];
    LoadSystemControls();
    CGDisplayRestoreColorSyncSettings();
    NSUserDefaults *owed = [NSUserDefaults standardUserDefaults];
    if ([owed boolForKey:@"gray"] && pSetGray) { pSetGray(false); [self owe:@"gray" to:NO]; }
    darkByUs = [owed boolForKey:@"dark"];

    NSURL *sup = [[[NSFileManager defaultManager] URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask] firstObject];
    NSURL *dir = [sup URLByAppendingPathComponent:@"Hush"];
    [[NSFileManager defaultManager] createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    savePath = [dir URLByAppendingPathComponent:@"settings.json"];
    runMark = [dir URLByAppendingPathComponent:@"running"];
    [[NSString stringWithFormat:@"%d", getpid()] writeToURL:runMark atomically:YES encoding:NSUTF8StringEncoding error:nil];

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
    [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown handler:^(NSEvent *e) { [self clickedSomewhere]; }];
    NSTimer *h = [NSTimer scheduledTimerWithTimeInterval:10 target:self selector:@selector(health) userInfo:nil repeats:YES]; h.tolerance = 3;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [self showPanel]; });
}

- (void)applicationWillTerminate:(NSNotification *)n {
    if (runMark) [[NSFileManager defaultManager] removeItemAtURL:runMark error:nil];   // a clean goodbye: do not reopen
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
    else if ([op isEqualToString:@"around"]) { aroundIds = a[@"ids"]; aroundK = [a[@"k"] doubleValue]; [self paintFocus:NO]; }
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
    else if ([op isEqualToString:@"screen"]) [self setScreen:a[@"key"] ctl:a[@"ctl"] to:[a[@"value"] doubleValue]];
    else if ([op isEqualToString:@"rescan"]) [self scanScreens];
    else if ([op isEqualToString:@"prefs"]) {
        matchAll = [a[@"bright"] isEqual:@"mirror"]; oneAtATime = [a[@"bright"] isEqual:@"single"]; wantKeys = [a[@"keys"] boolValue]; wantDock = [a[@"dock"] boolValue]; wantGuard = [a[@"guard"] boolValue];
        [self setKeys:[a[@"ask"] boolValue]]; [self setGuard]; [self setDock]; [self watchBrightness];
    }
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
    [self scale:out[0] by:d]; CGSetDisplayTransferByTable([d unsignedIntValue], 256, out[0], out[1], out[2]);
}
- (void)scale:(CGGammaValue *)t by:(NSNumber *)d {   // software brightness for screens that take no orders
    NSNumber *k = softDim[d]; if (k) for (int i = 0; i < 768; i++) t[i] *= k.floatValue;
}
- (void)restoreTables {
    for (NSNumber *d in baseTables) {
        CGGammaValue t[768]; [baseTables[d] getBytes:t length:sizeof t]; [self scale:t by:d];
        CGSetDisplayTransferByTable([d unsignedIntValue], 256, t, t + 256, t + 512);
    }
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
    BOOL same = focusTimer && [focusBuilt isEqualToString:focusMode] && focusWins.count == [NSScreen screens].count;
    for (NSScreen *s in [NSScreen screens]) { NSWindow *w = focusWins[@(ScreenID(s))]; if (!w || !NSEqualRects(w.frame, s.frame)) same = NO; }
    lastMouse = NSMakePoint(-1, -1);
    if (same) { [self paintFocus:NO]; [self moveFocus]; return; }   // only a slider moved
    [focusTimer invalidate]; focusTimer = nil; focusBuilt = focusMode; revealed = nil; [self watchFocusScroll:![focusMode isEqualToString:@"off"]];
    NSArray *old = [[[[focusWins allValues] arrayByAddingObjectsFromArray:[lowWins allValues]] arrayByAddingObjectsFromArray:[underWins allValues]] arrayByAddingObjectsFromArray:[[backWins allValues] arrayByAddingObjectsFromArray:[deskWins allValues]]]; [focusWins removeAllObjects]; [lowWins removeAllObjects]; [underWins removeAllObjects]; [backWins removeAllObjects]; [deskWins removeAllObjects];
    stackTries = [NSMutableDictionary dictionary]; holed = [NSMutableSet set]; stackFront = 0; litDock = litSide = wideDock = fadeDock = fadeSide = litDesk = fadeDesk = askDesk = nil; overview = wasOver = overDesk = NO; mainWin = 0;
    widgetLevel = CGWindowLevelForKey(kCGDesktopIconWindowLevelKey) + 1;   // where the quote card is. Only ever lowered, so the layer behind never jumps in front of a widget
    if ([focusMode isEqualToString:@"off"]) { for (NSWindow *w in old) [w orderOut:nil]; return; }
    for (NSScreen *s in [NSScreen screens]) {
        for (int low = 0; low < 2; low++) {   // notifications are at level 21: the menu bar and the Dock are darkened from above them, the rest of the screen from below
            NSWindow *w = Overlay(s, low ? CGWindowLevelForKey(kCGDockWindowLevelKey) : NSStatusWindowLevel);
            NSView *v = w.contentView; v.wantsLayer = YES;
            CALayer *l;
            if ([focusMode isEqualToString:@"window"]) { l = [CAShapeLayer layer]; CALayer *dock = [CAShapeLayer layer]; dock.frame = CGRectMake(0, 0, s.frame.size.width, s.frame.size.height); [v.layer addSublayer:dock]; CALayer *soft = [CAShapeLayer layer]; soft.frame = dock.frame; [v.layer addSublayer:soft]; if (!low) { underWins[@(ScreenID(s))] = [self underOn:s]; NSWindow *back = [self underOn:s]; back.level = CGWindowLevelForKey(kCGDesktopIconWindowLevelKey) + 1; backWins[@(ScreenID(s))] = back; NSWindow *desk = [self underOn:s]; desk.level = widgetLevel - 1; deskWins[@(ScreenID(s))] = desk; } }
            else {
                CAGradientLayer *g = [CAGradientLayer layer];
                if ([focusMode isEqualToString:@"spot"]) { g.type = kCAGradientLayerRadial; g.locations = @[@0, @0.7, @1]; }
                else { g.startPoint = CGPointMake(0.5, 0); g.endPoint = CGPointMake(0.5, 1); }
                l = g;
            }
            l.frame = CGRectMake(0, 0, s.frame.size.width, s.frame.size.height);
            [v.layer addSublayer:l];
            (low ? lowWins : focusWins)[@(ScreenID(s))] = w;
        }
    }
    [self paintFocus:NO]; [self moveFocus];
    for (NSNumber *k in focusWins) { [focusWins[k] orderFrontRegardless]; [lowWins[k] orderFrontRegardless]; }
    for (NSNumber *k in backWins) { [backWins[k] orderFrontRegardless]; [deskWins[k] orderFrontRegardless]; }   // always there, empty until needed: a window that appears while macOS clears the desktop could bring the others back
    // the old ones go a moment later, so a brighter focus never shows on the whole screen in between
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ for (NSWindow *w in old) [w orderOut:nil]; });
    [self focusEvery:[focusMode isEqualToString:@"window"] ? 0.06 : 1.0 / 60];
}
- (void)focusEvery:(double)t {
    if (focusTimer && fabs(focusTimer.timeInterval - t) < 0.001) return;
    [focusTimer invalidate];
    focusTimer = [NSTimer timerWithTimeInterval:t target:self selector:@selector(moveFocus) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:focusTimer forMode:NSRunLoopCommonModes];
}
- (NSWindow *)underOn:(NSScreen *)s {
    NSWindow *w = Overlay(s, NSNormalWindowLevel); w.contentView.wantsLayer = YES;
    for (int i = 0; i < 3; i++) {   // first the patches over the Stage Manager apps, then those over the widgets, on their own so they can light up, then the rest
        CALayer *l = [CAShapeLayer layer]; l.frame = CGRectMake(0, 0, s.frame.size.width, s.frame.size.height); [w.contentView.layer addSublayer:l];
    }
    return w;
}
- (void)paintFocus:(BOOL)softly {   // how dark the surroundings are: the slider, plus whatever the engine took off the scene to brighten the focus
    [CATransaction begin]; [CATransaction setDisableActions:!softly]; [CATransaction setAnimationDuration:0.25];
    for (NSNumber *k in focusWins) {
        for (NSWindow *w in @[focusWins[k], lowWins[k]]) {
            CALayer *l = [w.contentView.layer.sublayers lastObject];
            double dim = [revealed isEqual:k] || [wideDock isEqual:k] ? MIN(focusStrength, 0.2) : focusStrength;
            double alpha = overview ? 0 : 1 - (1 - dim) * ([aroundIds containsObject:k] ? aroundK : 1);
            id dark = (__bridge id)[[NSColor colorWithWhite:0 alpha:alpha] CGColor], none = (__bridge id)[[NSColor colorWithWhite:0 alpha:0] CGColor];
            if ([focusBuilt isEqualToString:@"window"]) { ((CAShapeLayer *)l).fillColor = (__bridge CGColorRef)dark; CAShapeLayer *u = (CAShapeLayer *)[((NSWindow *)underWins[k]).contentView.layer.sublayers lastObject]; u.fillColor = (__bridge CGColorRef)dark;
                CAShapeLayer *dock = (CAShapeLayer *)[w.contentView.layer.sublayers firstObject]; dock.fillColor = (__bridge CGColorRef)dark; dock.opacity = [litDock isEqual:k] ? 0 : 1;
                CAShapeLayer *side = (CAShapeLayer *)[((NSWindow *)underWins[k]).contentView.layer.sublayers firstObject]; side.fillColor = (__bridge CGColorRef)dark; side.opacity = [litSide isEqual:k] ? 0 : 1;
                CAShapeLayer *back = (CAShapeLayer *)[((NSWindow *)backWins[k]).contentView.layer.sublayers lastObject]; back.fillColor = (__bridge CGColorRef)dark;
                // Widgets come up softer than the active window. The wallpaper around them gets the rest of the darkness from behind, so it looks no different.
                double veil = MIN(alpha, MAX(0.3, 0.4 * focusStrength)), rest = 1 - (1 - alpha) / (1 - veil);
                id over = [litDesk isEqual:k] ? (__bridge id)[[NSColor colorWithWhite:0 alpha:veil] CGColor] : dark;
                ((CAShapeLayer *)((NSWindow *)underWins[k]).contentView.layer.sublayers[1]).fillColor = (__bridge CGColorRef)over; ((CAShapeLayer *)w.contentView.layer.sublayers[1]).fillColor = (__bridge CGColorRef)over;
                [CATransaction begin]; [CATransaction setDisableActions:YES];
                ((CAShapeLayer *)[((NSWindow *)deskWins[k]).contentView.layer.sublayers lastObject]).fillColor = [[NSColor colorWithWhite:0 alpha:rest] CGColor]; [CATransaction commit]; }
            else ((CAGradientLayer *)l).colors = [focusBuilt isEqualToString:@"spot"] ? @[none, none, dark] : @[dark, dark, none, none, dark, dark];
        }
    }
    [CATransaction commit];
}

// The way out of a very dark screen: at the menu bar the surroundings lighten, so the Hush icon can be found.
- (void)revealAt:(NSPoint)m {
    NSNumber *on = nil;
    for (NSScreen *s in [NSScreen screens]) {
        NSRect f = s.frame; double bar = MAX(NSMaxY(f) - NSMaxY(s.visibleFrame), 6);   // a hidden menu bar still opens at the very top
        if (m.x >= NSMinX(f) && m.x <= NSMaxX(f) && m.y <= NSMaxY(f) && m.y >= NSMaxY(f) - bar) { on = @(ScreenID(s)); break; }
    }
    if (on == revealed || [on isEqual:revealed]) return;
    revealed = on; [self paintFocus:YES];
}
// control + option + command + scroll, anywhere: up is lighter, down is darker. Watched only while a focus mode is on.
- (void)watchFocusScroll:(BOOL)on {
    if (on == (focusScroll != nil)) return;
    if (!on) { [NSEvent removeMonitor:focusScroll]; [NSEvent removeMonitor:focusScrollOwn]; focusScroll = focusScrollOwn = nil; return; }
    __weak Hush *me = self; focusSum = 0;
    focusScroll = [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskScrollWheel handler:^(NSEvent *e) { [me focusScrolled:e]; }];
    focusScrollOwn = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskScrollWheel handler:^NSEvent *(NSEvent *e) { return [me focusScrolled:e] ? nil : e; }];
}
- (BOOL)focusScrolled:(NSEvent *)e {
    NSEventModifierFlags want = NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagCommand;
    if ((e.modifierFlags & want) != want) return NO;
    double d = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / 6 : e.scrollingDeltaY * 3;
    focusSum += e.directionInvertedFromDevice ? d : -d;   // follows the fingers or the wheel, whichever way scrolling is set
    int by = (int)focusSum; if (by) { focusSum -= by; [self cmd:@"focus" args:@{ @"by": @(by) }]; }
    return YES;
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

// The Dock's own rectangle, or an empty one when macOS does not say or it makes no sense for this screen.
- (NSRect)dockOn:(NSScreen *)s {
    NSRect f = s.frame, v = s.visibleFrame; if (!pDockRect || !pCut) return NSZeroRect;
    double low = NSMinY(v) - NSMinY(f), left = NSMinX(v) - NSMinX(f), right = NSMaxX(f) - NSMaxX(v), deep = MAX(low, MAX(left, right)); if (deep < 2) return NSZeroRect;
    CGRect r = CGRectZero; pDockRect(&r); if (!(r.size.width > 20 && r.size.height > 20)) return NSZeroRect;
    double top = [[[NSScreen screens] firstObject] frame].size.height;
    NSRect d = NSIntersectionRect(NSMakeRect(r.origin.x, top - r.origin.y - r.size.height, r.size.width, r.size.height), f);
    BOOL flat = low >= left && low >= right; double thick = flat ? d.size.height : d.size.width, length = flat ? d.size.width : d.size.height;
    if (thick < 10 || thick > deep * 2.5 || length < 40 || length > (flat ? f.size.width : f.size.height) * 0.99) return NSZeroRect;
    NSRect strip = flat ? NSMakeRect(NSMinX(f), NSMinY(f), f.size.width, low) : left > right ? NSMakeRect(NSMinX(f), NSMinY(f), left, f.size.height) : NSMakeRect(NSMaxX(v), NSMinY(f), right, f.size.height);
    return NSIntersectsRect(d, strip) ? d : NSZeroRect;
}
// Pointing at the Dock or at the apps Stage Manager keeps at the side lights them up, so you can see what you are choosing.
// cards: where those apps are right now, for each display. When a window has pushed them away there are none, and nothing lights up.
- (void)lightAt:(NSPoint)m cards:(NSDictionary *)cards {
    NSNumber *dock = nil, *side = nil, *wide = nil; BOOL held = [NSEvent pressedMouseButtons] != 0;   // dragging something past is not pointing at it
    for (NSScreen *s in [NSScreen screens]) {
        NSRect f = s.frame, v = s.visibleFrame; NSNumber *k = @(ScreenID(s));
        if (m.x < NSMinX(f) || m.x > NSMaxX(f) || m.y < NSMinY(f) || m.y > NSMaxY(f)) continue;
        double more = [litDock isEqual:k] ? 40 : 0;   // enlarged icons reach further out
        if ((NSMinY(v) - NSMinY(f) > 1 && m.y < NSMinY(v) + more) || (NSMinX(v) - NSMinX(f) > 1 && m.x < NSMinX(v) + more) || (NSMaxX(f) - NSMaxX(v) > 1 && m.x > NSMaxX(v) - more)) {
            NSRect d = [self dockOn:s], near = NSInsetRect(d, -12, -12);
            if (held && ![litDock isEqual:k]) break;
            if (NSIsEmptyRect(d)) wide = k;   // shape unknown: lighten the whole screen a little, as at the menu bar
            else if (NSMinY(v) - NSMinY(f) > 1 ? m.x >= NSMinX(near) && m.x <= NSMaxX(near) : m.y >= NSMinY(near) && m.y <= NSMaxY(near)) dock = k;
        } else {
            NSRect all = NSZeroRect; for (NSValue *c in cards[k]) all = NSUnionRect(all, c.rectValue);
            if (!NSIsEmptyRect(all) && (!held || [litSide isEqual:k])) {
                if (NSMidX(all) < NSMidX(f)) { all.size.width += all.origin.x - NSMinX(f); all.origin.x = NSMinX(f); } else all.size.width = NSMaxX(f) - all.origin.x;   // out to the edge of the screen
                NSRect near = NSInsetRect(all, -8, -16); if (m.x >= NSMinX(near) && m.x <= NSMaxX(near) && m.y >= NSMinY(near) && m.y <= NSMaxY(near)) side = k;
            }
        }
        break;
    }
    BOOL d = dock == litDock || [dock isEqual:litDock], c = side == litSide || [side isEqual:litSide], w = wide == wideDock || [wide isEqual:wideDock];
    if (d && c && w) return;
    NSTimeInterval end = [NSDate timeIntervalSinceReferenceDate] + 0.3;
    if (!d) { if (litDock) { fadeDock = litDock; dockFade = end; } litDock = dock; }
    if (!c) { if (litSide) { fadeSide = litSide; sideFade = end; } litSide = side; }
    wideDock = wide; [self paintFocus:YES];
}
// A click on the desktop lights up the widgets of that display, until another window or app is used.
- (void)lightWidgets:(NSNumber *)k {
    if (k == litDesk || [k isEqual:litDesk]) return;
    if (litDesk) { fadeDesk = litDesk; deskFade = [NSDate timeIntervalSinceReferenceDate] + 0.3; }
    litDesk = k; widgetsAt = 0; deskBare = NO; [self paintFocus:YES];
}
// Mission Control and App Exposé show every window to choose from, so the dark goes away until one is chosen. macOS covers each display with a window of its own meanwhile:
// up to macOS 26 one of the Dock at level 18, which it also uses for showing the desktop, and from macOS 27 one of WindowManager at level 19.
- (void)checkOverview {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate]; if (now - overviewAt < 0.05) return; overviewAt = now;
    NSArray *list = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    double top = [[[NSScreen screens] firstObject] frame].size.height; BOOL over = NO, choose = NO;
    for (NSDictionary *w in list) {
        int layer = [w[(__bridge NSString *)kCGWindowLayer] intValue]; CGRect r;
        if ((layer != 18 && layer != 19) || !CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(__bridge NSString *)kCGWindowBounds], &r)) continue;
        NSRect f = NSMakeRect(r.origin.x, top - r.origin.y - r.size.height, r.size.width, r.size.height); BOOL whole = NO;
        for (NSScreen *s in [NSScreen screens]) if (NSContainsRect(NSInsetRect(f, -1, -1), s.frame)) whole = YES;
        if (!whole && layer == 19) continue;   // Stage Manager has small ones there too
        NSString *app = [[NSRunningApplication runningApplicationWithProcessIdentifier:[w[(__bridge NSString *)kCGWindowOwnerPID] intValue]] bundleIdentifier];
        if (layer == 18 && [app isEqualToString:@"com.apple.dock"]) over = YES;
        if (layer == 19 && [app isEqualToString:@"com.apple.WindowManager"]) choose = YES;
    }
    if (over && !wasOver) overDesk = now - askedAt < 1;   // it came from a click on the desktop
    wasOver = over; if (over && !overDesk) choose = YES;
    if (choose == overview) return;
    overview = choose; [self paintFocus:YES];
}
- (void)noteClick:(NSPoint)m {
    if (overview) return;   // that click chooses a window
    NSNumber *k = nil; for (NSScreen *s in [NSScreen screens]) if (NSPointInRect(m, s.visibleFrame)) k = @(ScreenID(s));
    if (!k) return;   // the menu bar and the Dock change nothing
    double top = [[[NSScreen screens] firstObject] frame].size.height; int mine = getpid();
    NSArray *list = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    for (NSDictionary *w in list) {
        int layer = [w[(__bridge NSString *)kCGWindowLayer] intValue]; NSString *name = w[(__bridge NSString *)kCGWindowOwnerName]; CGRect r;
        if (layer < 0 || (layer > 10 && ![name isEqual:@"Spotlight"]) || [w[(__bridge NSString *)kCGWindowOwnerPID] intValue] == mine || [w[(__bridge NSString *)kCGWindowAlpha] doubleValue] < 0.05) continue;
        if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(__bridge NSString *)kCGWindowBounds], &r)) continue;
        NSRect f = NSMakeRect(r.origin.x, top - r.origin.y - r.size.height, r.size.width, r.size.height);
        if (NSPointInRect(m, f) && !([name isEqual:@"WindowManager"] && ![self cardOn:f])) { k = nil; break; }   // a window, or a Stage Manager app
    }
    askDesk = k; if (k) askedAt = [NSDate timeIntervalSinceReferenceDate]; else [self lightWidgets:nil];   // followWindow lights them once the desktop is really in use
}
// The parts of the widgets that no window covers
- (CGPathRef)widgetPathOn:(NSScreen *)s behind:(NSArray *)windows CF_RETURNS_RETAINED {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate]; NSRect f = s.frame; CGPathRef p = CGPathCreateMutable();
    if (now - widgetsAt > 0.3) { widgetsAt = now; widgets = [self widgetFrames:&widgetLevel]; }
    NSRect c = cardWin.frame; NSArray *all = cardWin.visible && !cardBig && !cardTop ? [widgets arrayByAddingObject:@[@(c.origin.x), @(c.origin.y), @(c.size.width), @(c.size.height)]] : widgets;   // the quote card is one of them
    for (NSArray *o in all) {
        NSRect r = NSIntersectionRect(NSIntegralRect([self rect:o]), s.visibleFrame); if (NSIsEmptyRect(r)) continue;
        CGPathRef one = CGPathCreateWithRect(CGRectOffset(r, -f.origin.x, -f.origin.y), NULL); p = Combine(pJoin, p, one, NO); CGPathRelease(one);
    }
    for (NSValue *o in windows) if (NSIntersectsRect(o.rectValue, f)) { CGPathRef one = CGPathCreateWithRect(CGRectOffset(o.rectValue, -f.origin.x, -f.origin.y), NULL); p = Combine(pCut, p, one, NO); CGPathRelease(one); }
    return p;
}
// Window mode. The dark layer sits directly behind the active window, so macOS moves the window over it with no lag.
// What floats above ordinary windows (menu bar, Dock, floating windows of other apps) is darkened by a second layer on top.
// If macOS does not keep the first layer in place, the top layer covers everything and has a hole that follows the window.
// The menu bar and the Dock go to the upper window, everything between them to the lower one, so nothing is darkened twice and notifications float over the dark in their own shape.
- (void)splitOn:(NSScreen *)s {
    NSNumber *k = @(ScreenID(s)); NSWindow *high = focusWins[k], *low = lowWins[k]; if (!high || !low) return;
    NSRect f = high.frame, v = NSIntersectionRect(s.visibleFrame, f);
    CGMutablePathRef edges = CGPathCreateMutable(); AddWithout(edges, f, v, f.origin); CGPathRef middle = CGPathCreateWithRect(CGRectOffset(v, -f.origin.x, -f.origin.y), NULL);
    for (NSWindow *w in @[high, low]) for (CALayer *l in w.contentView.layer.sublayers) {
        if (!l.mask) { CAShapeLayer *m = [CAShapeLayer layer]; m.frame = l.frame; l.mask = m; }
        SetPath((CAShapeLayer *)l.mask, w == high ? edges : middle);
    }
    CGPathRelease(edges); CGPathRelease(middle);
}
// The active window of the front app, given its windows from front to back as [number, frame]. A list, menu or dialog that opens over a window belongs to it, and both stay lit:
// it is new, smaller, and mostly on top of the active window, or, when nobody saw it open, right in the middle of a larger one. This is remembered while other apps are in use.
- (NSInteger)mainOf:(NSArray *)own pid:(pid_t)pid {
    popWins = [NSMutableSet set]; if (!own.count) { mainWin = 0; return 0; }
    if (!knownWins || knownWins.count > 500) knownWins = [NSMutableSet set];
    if (!parentOf || parentOf.count > 500) parentOf = [NSMutableDictionary dictionary];
    NSMutableSet *there = [NSMutableSet set], *passed = [NSMutableSet set]; NSRect was = NSZeroRect;
    for (NSArray *o in own) { [there addObject:o[0]]; if (pid == mainPid && [o[0] integerValue] == mainWin) was = [o[1] rectValue]; }
    NSInteger now = 0; NSUInteger at = 0;
    for (NSArray *o in own) {
        NSNumber *no = o[0], *parent = parentOf[no]; NSRect f = [o[1] rectValue]; at++;
        if (parent && [passed containsObject:parent]) { [parentOf removeObjectForKey:no]; parent = nil; [knownWins addObject:no]; }   // behind its parent: a window of its own after all
        [passed addObject:no];
        if (now) { if (!parent) [knownWins addObject:no]; continue; }
        if (!parent && ![knownWins containsObject:no] && !(pid == mainPid && [no integerValue] == mainWin)) {
            NSRect c = NSIntersectionRect(f, was); double area = f.size.width * f.size.height;
            if (area < was.size.width * was.size.height * 0.8 && c.size.width * c.size.height > area * 0.5) parent = @(mainWin);
            for (NSUInteger i = at; i < own.count && !parent; i++) {
                NSRect g = [own[i][1] rectValue]; if (area < g.size.width * g.size.height * 0.8 && fabs(NSMidX(f) - NSMidX(g)) < 6 && NSContainsRect(NSInsetRect(g, -10, -10), f)) parent = own[i][0];
            }
            if (parent) parentOf[no] = parent;
        }
        if (parent && [there containsObject:parent]) { [popWins addObject:no]; continue; }
        now = [no integerValue]; if (!parent) [knownWins addObject:no];
    }
    if (!now) now = [own[0][0] integerValue];
    mainPid = pid; return mainWin = now;
}
- (void)followWindow {
    pid_t pid = [[[NSWorkspace sharedWorkspace] frontmostApplication] processIdentifier];
    NSMutableDictionary *ours = [NSMutableDictionary dictionary]; for (NSNumber *k in underWins) ours[@([underWins[k] windowNumber])] = k;   // window number -> display id
    NSArray *list = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    double top = [[[NSScreen screens] firstObject] frame].size.height;   // CG counts from the top, AppKit from the bottom
    NSInteger front = 0; NSRect fr = NSZeroRect;
    NSMutableSet *seen = [NSMutableSet set], *above = [NSMutableSet set], *early = [NSMutableSet set], *late = [NSMutableSet set];   // displays: layer found, found above the active window, other windows over the layer listed before and after the active one
    NSMutableArray *floats = [NSMutableArray array], *panels = [NSMutableArray array], *plain = [NSMutableArray array];
    NSMutableDictionary *cards = [NSMutableDictionary dictionary];   // display id -> places of the Stage Manager apps
    NSMutableArray *boxes = [NSMutableArray array];   // where Stage Manager shows previews
    for (NSDictionary *w in list) {
        CGRect r; if (![w[(__bridge NSString *)kCGWindowOwnerName] isEqual:@"WindowManager"] || !CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(__bridge NSString *)kCGWindowBounds], &r)) continue;
        NSRect f = NSMakeRect(r.origin.x, top - r.origin.y - r.size.height, r.size.width, r.size.height); if ([self cardOn:f]) [boxes addObject:[NSValue valueWithRect:NSInsetRect(f, -10, -10)]];
    }
    NSMutableArray *own = [NSMutableArray array];
    for (NSDictionary *w in list) {
        CGRect r; if ([w[(__bridge NSString *)kCGWindowLayer] intValue] || [w[(__bridge NSString *)kCGWindowOwnerPID] intValue] != pid || [w[(__bridge NSString *)kCGWindowAlpha] doubleValue] < 0.05 || ours[w[(__bridge NSString *)kCGWindowNumber]]) continue;
        if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(__bridge NSString *)kCGWindowBounds], &r) || r.size.width < 80 || r.size.height < 60) continue;
        NSRect f = NSMakeRect(r.origin.x, top - r.origin.y - r.size.height, r.size.width, r.size.height);
        BOOL preview = NO; for (NSValue *o in boxes) if (NSContainsRect(o.rectValue, f)) { preview = YES; break; }   // after a click on the desktop every window of the front app can be a small preview at the side. None of them is the active window
        if (!preview) [own addObject:@[w[(__bridge NSString *)kCGWindowNumber], [NSValue valueWithRect:f]]];
    }
    NSInteger active = [self mainOf:own pid:pid];
    // macOS draws save and open windows, among others, from a helper app, in a second window of the same size right behind. The dark goes behind that one too.
    // When it is a window of some other app instead, it is hidden anyway.
    NSRect same = NSZeroRect;
    if (active) for (NSDictionary *w in list) {
        NSNumber *no = w[(__bridge NSString *)kCGWindowNumber]; CGRect r;
        if ([w[(__bridge NSString *)kCGWindowLayer] intValue] || ours[no] || !CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(__bridge NSString *)kCGWindowBounds], &r)) continue;
        NSRect f = NSMakeRect(r.origin.x, top - r.origin.y - r.size.height, r.size.width, r.size.height);
        if (NSIsEmptyRect(same)) { if ([no integerValue] == active) same = f; continue; }
        if ([w[(__bridge NSString *)kCGWindowAlpha] doubleValue] < 0.05) continue;
        if (!NSContainsRect(NSInsetRect(same, -3, -3), f) || !NSContainsRect(NSInsetRect(f, -3, -3), same)) break;
        active = [no integerValue];
    }
    for (NSDictionary *w in list) {   // front to back
        int layer = [w[(__bridge NSString *)kCGWindowLayer] intValue], owner = [w[(__bridge NSString *)kCGWindowOwnerPID] intValue];
        CGRect r; if (layer < 0 || layer > 23 || layer == 20 || !CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(__bridge NSString *)kCGWindowBounds], &r)) continue;
        NSRect f = NSMakeRect(r.origin.x, top - r.origin.y - r.size.height, r.size.width, r.size.height);
        BOOL clear = [w[(__bridge NSString *)kCGWindowAlpha] doubleValue] < 0.05;
        NSNumber *no = w[(__bridge NSString *)kCGWindowNumber];
        NSNumber *card = !clear && [w[(__bridge NSString *)kCGWindowOwnerName] isEqual:@"WindowManager"] && !(front && NSPointInRect(NSMakePoint(NSMidX(f), NSMidY(f)), fr)) ? [self cardOn:f] : nil;   // behind the window it is hidden
        if (card) {
            if (!cards[card]) cards[card] = [NSMutableArray array];
            [cards[card] addObject:[NSValue valueWithRect:f]];
        }
        if (layer > 0) {
            NSString *name = w[(__bridge NSString *)kCGWindowOwnerName]; BOOL lit = [name isEqual:@"Spotlight"] || (layer > 10 && ![@[@"Dock", @"Window Server", @"WindowManager", @"Notification Center", @"NotificationCenter", @"Hush"] containsObject:name ?: @"Dock"]);
            if (!clear && !card) { if (lit) [panels addObject:[NSValue valueWithRect:f]]; else if (layer <= 10 && owner != pid) [floats addObject:[NSValue valueWithRect:f]]; }
            continue;
        }
        NSNumber *mine = ours[no]; if (mine) { [seen addObject:mine]; if (!front) [above addObject:mine]; continue; }
        if (!front && owner == pid && [popWins containsObject:no]) { [panels addObject:[NSValue valueWithRect:f]]; [plain addObject:[NSValue valueWithRect:f]]; continue; }   // lit along with the active window
        if (active && [no integerValue] == active) { front = [no integerValue]; fr = f; [plain addObject:[NSValue valueWithRect:f]]; continue; }
        if (!card && [w[(__bridge NSString *)kCGWindowOwnerName] isEqual:@"WindowManager"]) continue;   // invisible helpers of Stage Manager do not count
        if (!clear) [plain addObject:[NSValue valueWithRect:f]];
        if (!clear) for (NSNumber *k in underWins) if (![seen containsObject:k]) { NSRect c = NSIntersectionRect(f, [underWins[k] frame]); if (c.size.width > 20 && c.size.height > 20) [front ? late : early addObject:k]; }
    }
    // Each display is looked after by itself. Where the active window is, the layer goes right behind it. Elsewhere it goes over every ordinary window.
    NSNumber *home = nil; double most = 0;
    if (front) for (NSNumber *k in underWins) { NSRect c = NSIntersectionRect(fr, [underWins[k] frame]); double area = c.size.width * c.size.height; if (area > most) { most = area; home = k; } }
    NSMutableSet *with = [NSMutableSet set];   // displays that show the active window. With separate Spaces that is only one, even when it reaches over the edge
    for (NSNumber *k in underWins) if ([k isEqual:home] || (front && ![NSScreen screensHaveSeparateSpaces] && NSIntersectsRect(fr, [underWins[k] frame]))) [with addObject:k];
    // Go by what macOS did, not by the click: Finder owns the desktop, so the widgets light up only while it is the active app. The windows may stay, or come back without another click.
    if (askDesk || litDesk) {
        BOOL finder = [[[[NSWorkspace sharedWorkspace] frontmostApplication] bundleIdentifier] isEqualToString:@"com.apple.finder"];
        if (askDesk && finder) { NSNumber *k = askDesk; askDesk = nil; [self lightWidgets:k]; }
        else if ([NSDate timeIntervalSinceReferenceDate] - askedAt > 1) askDesk = nil;
        if (litDesk) { BOOL bare = ![with containsObject:litDesk]; if (!finder || (deskBare && !bare)) [self lightWidgets:nil]; else deskBare = bare; }   // another app is active, or a Finder window came back
    }
    if (front != stackFront) { stackFront = front; [stackTries removeAllObjects]; }
    for (NSNumber *k in underWins) {
        BOOL here = [with containsObject:k], ok = [seen containsObject:k] && ![late containsObject:k] && ![(here ? above : early) containsObject:k]; NSWindow *u = underWins[k];
        if (ok) { stackTries[k] = @0; if ([holed containsObject:k]) { [holed removeObject:k]; u.alphaValue = 1; } continue; }
        if (!front && [NSDate timeIntervalSinceReferenceDate] - askedAt < 0.5) continue;   // the desktop was just clicked: let macOS move the windows away undisturbed
        int n = [stackTries[k] intValue] + 1; stackTries[k] = @(n);
        if (n > 8) [holed addObject:k];
        if (n > 8 && n % 16) continue;   // keep trying now and then, unseen, and go back as soon as it works
        if (here) [u orderWindow:NSWindowBelow relativeTo:front]; else [u orderFrontRegardless];
    }
    [self lightAt:[NSEvent mouseLocation] cards:cards]; NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    for (NSScreen *s in [NSScreen screens]) {
        NSNumber *k = @(ScreenID(s)); NSWindow *w = focusWins[k]; if (!w) continue;
        BOOL hole = [holed containsObject:k]; NSRect win = [with containsObject:k] ? fr : NSZeroRect;
        NSRect f = w.frame, v = s.visibleFrame; CAShapeLayer *l = (CAShapeLayer *)[w.contentView.layer.sublayers lastObject];
        CGMutablePathRef p = CGPathCreateMutable(), dp = CGPathCreateMutable();
        NSRect edge[4] = { NSMakeRect(NSMinX(f), NSMaxY(v), f.size.width, NSMaxY(f) - NSMaxY(v)), NSMakeRect(NSMinX(f), NSMinY(f), f.size.width, NSMinY(v) - NSMinY(f)),   // menu bar, Dock below
            NSMakeRect(NSMinX(f), NSMinY(v), NSMinX(v) - NSMinX(f), v.size.height), NSMakeRect(NSMaxX(v), NSMinY(v), NSMaxX(f) - NSMaxX(v), v.size.height) };        // Dock at a side
        if (hole) {
            CGRect all = CGRectMake(0, 0, f.size.width, f.size.height), h = CGRectIntersection(CGRectOffset(win, -f.origin.x, -f.origin.y), all);
            CGPathAddRect(p, NULL, all); if (!CGRectIsEmpty(h) && h.size.width > 30 && h.size.height > 30) CGPathAddRoundedRect(p, NULL, h, 11, 11);
        } else {
            for (int i = 0; i < 4; i++) AddWithout(p, edge[i], win, f.origin);
            for (NSValue *o in floats) {
                NSRect r = o.rectValue; if (!NSIntersectsRect(r, f) || r.size.width > f.size.width * 0.8 || r.size.height > f.size.height * 0.8) continue;   // that big, it is an invisible helper window
                CGRect q = CGRectOffset(r, -f.origin.x, -f.origin.y); double c = MIN(10, MIN(q.size.width, q.size.height) / 2); CGPathAddRoundedRect(p, NULL, q, c, c);
            }
        }
        l.fillRule = hole ? kCAFillRuleEvenOdd : kCAFillRuleNonZero;
        // A lit shape is cut out of the dark, and a patch of the same shape fades out or in over the gap. When all is dark there is no cut, so no seam shows.
        CGPathRef dark = p, patch = dp, rest = CGPathCreateWithRect(CGRectOffset(v, -f.origin.x, -f.origin.y), NULL), apps = CGPathCreateMutable();   // the edges belong to the top layer, never darkened twice
        NSRect d = [litDock isEqual:k] || (now < dockFade && [fadeDock isEqual:k]) ? [self dockOn:s] : NSZeroRect;
        if (!NSIsEmptyRect(d)) {
            CGPathRef shape = Rounded(CGRectOffset(d, -f.origin.x, -f.origin.y), MIN(d.size.width, d.size.height) * 0.36), under = CGPathCreateWithRect(CGRectOffset(win, -f.origin.x, -f.origin.y), NULL);
            dark = Combine(pCut, dark, shape, hole); CGPathRelease(patch); patch = Combine(pCut, shape, under, NO); CGPathRelease(under);
        }
        if (pCut && pJoin && ([litSide isEqual:k] || (now < sideFade && [fadeSide isEqual:k]))) {
            // Each app sits in a larger invisible box. The dark is lifted from in front of the box and put behind it, so only the app itself lights up.
            CGMutablePathRef behind = CGPathCreateMutable();
            for (NSValue *o in cards[k]) { NSRect r = NSIntersectionRect(NSIntegralRect(o.rectValue), v); if (NSIsEmptyRect(r)) continue;
                CGPathAddRect(behind, NULL, CGRectOffset(r, -f.origin.x, -f.origin.y)); CGPathRef one = CGPathCreateWithRect(CGRectOffset(r, -f.origin.x, -f.origin.y), NULL); apps = Combine(pJoin, apps, one, NO); CGPathRelease(one); }
            NSWindow *back = backWins[k]; SetPath([back.contentView.layer.sublayers lastObject], behind); CGPathRelease(behind);
            rest = Combine(pCut, rest, apps, NO); if (hole) dark = Combine(pCut, dark, apps, YES);
        } else { CGPathRef empty = CGPathCreateMutable(); SetPath([((NSWindow *)backWins[k]).contentView.layer.sublayers lastObject], empty); CGPathRelease(empty); }
        CGPathRef glow = CGPathCreateMutable(), none = CGPathCreateMutable(); NSWindow *desk = deskWins[k];
        if (pCut && pJoin && ([litDesk isEqual:k] || (now < deskFade && [fadeDesk isEqual:k]))) {
            CGPathRelease(glow); glow = [self widgetPathOn:s behind:plain]; rest = Combine(pCut, rest, glow, NO); if (hole) dark = Combine(pCut, dark, glow, YES);
            if (desk.level != widgetLevel - 1) desk.level = widgetLevel - 1;
            SetPath([desk.contentView.layer.sublayers lastObject], glow);
        } else SetPath([desk.contentView.layer.sublayers lastObject], none);
        if (hole) for (NSValue *o in panels) {   // Spotlight and the like float over everything and stay lit, whole
            NSRect r = o.rectValue; if (!NSIntersectsRect(r, f) || MIN(r.size.width, r.size.height) < 30 || r.size.width > f.size.width * 0.8 || r.size.height > f.size.height * 0.8) continue;
            CGPathRef one = Rounded(CGRectOffset(r, -f.origin.x, -f.origin.y), 20); dark = Combine(pCut, dark, one, YES); CGPathRelease(one);
        }
        NSArray *over = w.contentView.layer.sublayers, *under = ((NSWindow *)underWins[k]).contentView.layer.sublayers;
        NSArray *low = ((NSWindow *)lowWins[k]).contentView.layer.sublayers; [self splitOn:s];
        SetPath(l, dark); SetPath([over firstObject], patch); SetPath([low lastObject], dark); SetPath([low firstObject], patch); SetPath(low[1], hole ? glow : none); SetPath([under lastObject], rest); SetPath([under firstObject], apps);
        SetPath(over[1], hole ? glow : none); SetPath(under[1], hole ? none : glow); CGPathRelease(glow); CGPathRelease(none);
        CGPathRelease(dark); CGPathRelease(patch); CGPathRelease(rest); CGPathRelease(apps);
    }
    [CATransaction commit];
    if (holed.count) { [CATransaction flush]; for (NSNumber *k in holed) [underWins[k] setAlphaValue:0]; }   // only once the top layer has taken over
    [self focusEvery:home && [holed containsObject:home] ? 1.0 / 60 : 0.06];
}
- (NSNumber *)cardOn:(NSRect)r {   // the display a Stage Manager app is on: small and near a side. While it moves to the middle it is not one
    for (NSScreen *s in [NSScreen screens]) {
        NSRect f = s.frame; double x = NSMidX(r); if (!NSPointInRect(NSMakePoint(x, NSMidY(r)), f)) continue;
        BOOL small = MIN(r.size.width, r.size.height) >= 16 && r.size.width < f.size.width / 4 && r.size.height < f.size.height / 2;
        return small && (x < NSMinX(f) + f.size.width * 0.2 || x > NSMaxX(f) - f.size.width * 0.2) ? @(ScreenID(s)) : nil;
    }
    return nil;
}
- (void)moveFocus {
    BOOL spot = [focusMode isEqualToString:@"spot"];
    NSPoint m = [NSEvent mouseLocation]; [self checkOverview]; [self revealAt:m];
    if ([focusMode isEqualToString:@"window"]) { if (!overview) [self followWindow]; return; }
    if (NSEqualPoints(m, lastMouse)) return; lastMouse = m;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    for (NSNumber *k in focusWins) {
        for (NSWindow *w in @[focusWins[k], lowWins[k]]) {
            NSRect f = w.frame; CALayer *l = [w.contentView.layer.sublayers lastObject];
            double H = f.size.height, W = f.size.width, x = m.x - f.origin.x, y = m.y - f.origin.y;
            if (spot) {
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
    }
    for (NSScreen *s in [NSScreen screens]) [self splitOn:s];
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
    [self scanScreens];
}
- (void)screensChanged {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(screensSettled) object:nil];
    [self performSelector:@selector(screensSettled) withObject:nil afterDelay:0.5];
}
- (void)screensSettled { [self hideFilters]; [filterWins removeAllObjects]; [self sendDisplays]; [self placeAll]; [self performSelector:@selector(placeAll) withObject:nil afterDelay:2]; }   // macOS may still be shuffling windows, so look twice
- (void)woke { [self cmd:@"wake" args:@{}]; [self performSelector:@selector(scanScreens) withObject:nil afterDelay:4]; [self health]; }   // monitors need a moment after sleep
- (void)sendFront:(NSRunningApplication *)a {
    if (!a.bundleIdentifier || [a.bundleIdentifier isEqualToString:[[NSBundle mainBundle] bundleIdentifier]]) return;
    [self cmd:@"front" args:@{ @"bundle": a.bundleIdentifier, @"name": a.localizedName ?: a.bundleIdentifier }];
}
- (void)frontChanged:(NSNotification *)n {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(appSwitched) object:nil]; [self performSelector:@selector(appSwitched) withObject:nil afterDelay:0.25];
    NSRunningApplication *now = n.userInfo[NSWorkspaceApplicationKey]; [self sendFront:now];
    if ([focusBuilt isEqualToString:@"window"]) [self moveFocus];
}
- (void)sendApps {
    NSMutableArray *l = [NSMutableArray array];
    for (NSRunningApplication *a in [[NSWorkspace sharedWorkspace] runningApplications])
        if (a.activationPolicy == NSApplicationActivationPolicyRegular && a.bundleIdentifier && a.localizedName) [l addObject:@{ @"bundle": a.bundleIdentifier, @"name": a.localizedName }];
    [l sortUsingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) { return [x[@"name"] localizedCaseInsensitiveCompare:y[@"name"]]; }];
    [self cmd:@"apps" args:@{ @"list": l }];
}
- (void)pollSystem {
    if (!panel.visible) return;
    NSMutableDictionary *d = [ReadSystem() mutableCopy]; d[@"keysOk"] = @((BOOL)(tap != NULL)); d[@"keysWanted"] = @([self needKeys]); [self cmd:@"sys" args:d];
    [self readAppleScreens]; [self sendScreens];
}

// ---------------------------------------------------------------- brightness, contrast and volume of each screen
- (void)scanScreens {
    int no = ++scanNo; NSMutableArray *list = [NSMutableArray array]; NSMutableSet *used = [NSMutableSet set];
    for (NSScreen *s in [NSScreen screens]) {
        HushScreen *h = [[HushScreen alloc] init]; h.did = ScreenID(s); h.name = s.localizedName ?: @"Display"; h.val = [NSMutableDictionary dictionary]; h.max = [NSMutableDictionary dictionary];
        NSString *k = [self keyOf:s]; for (int i = 2; [used containsObject:k]; i++) k = [NSString stringWithFormat:@"%@#%d", [self keyOf:s], i];   // two of the same model
        h.key = k; [used addObject:k]; float v = -1;
        if (pGetBright && pSetBright && (!pCanBright || pCanBright(h.did)) && pGetBright(h.did, &v) == 0 && v >= 0) { h.kind = @"apple"; h.val[@"bright"] = @(v * 100); }
        else {
            h.kind = @"wait";
            for (HushScreen *o in screens) if ([o.key isEqualToString:k] && ![o.kind isEqualToString:@"wait"]) { h.kind = o.kind; h.val = o.val; h.max = o.max; h.service = o.service; }   // keep the old answer until the new one is in
        }
        [list addObject:h];
    }
    screens = list; [self applySoft]; [self sendScreens];
    NSMutableArray *ask = [NSMutableArray array]; for (HushScreen *h in list) if (![h.kind isEqualToString:@"apple"]) [ask addObject:h];
    if (!ask.count) return;
    dispatch_async(ddc, ^{
        NSMutableArray *sv = MonitorServices(); NSMutableDictionary *got = [NSMutableDictionary dictionary], *mine = [NSMutableDictionary dictionary];
        for (int pass = 0; pass < 3; pass++) for (HushScreen *h in ask) {   // full identity first, then without the serial number, then the only one left
            if (mine[h.key]) continue;
            for (NSDictionary *d in [sv copy]) {
                uint32_t a = 0, b = 0, c = 0; NSData *e = d[@"e"]; BOOL known = e && edid_ids(e.bytes, (int)e.length, &a, &b, &c);
                BOOL same = known && a == CGDisplayVendorNumber(h.did) && b == CGDisplayModelNumber(h.did);
                if (pass == 0 ? same && c == CGDisplaySerialNumber(h.did) : pass == 1 ? same : sv.count == 1 && ask.count - mine.count == 1) { mine[h.key] = d[@"s"]; [sv removeObject:d]; break; }
            }
        }
        for (HushScreen *h in ask) {
            id s = mine[h.key]; if (!s) continue;
            NSMutableDictionary *r = [NSMutableDictionary dictionary]; int v, m;
            for (NSString *c in @[@"bright", @"contrast", @"volume"]) {
                if (MonitorGet(s, ControlCode(c), &v, &m)) r[c] = @[@(v), @(m)];
                else if ([c isEqualToString:@"bright"]) break;   // no answer at all: do not keep knocking
            }
            if (r[@"bright"]) got[h.key] = @{ @"s": s, @"r": r };
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (no != self->scanNo) return;   // screens changed again meanwhile
            for (HushScreen *h in ask) {
                NSDictionary *g = got[h.key]; NSMutableDictionary *val = [NSMutableDictionary dictionary], *max = [NSMutableDictionary dictionary];
                if (g) {
                    h.kind = @"ddc"; h.service = g[@"s"];
                    for (NSString *c in g[@"r"]) { NSArray *x = g[@"r"][c]; max[c] = x[1]; val[c] = @([x[0] doubleValue] * 100 / [x[1] doubleValue]); }
                } else {
                    NSNumber *old = [[NSUserDefaults standardUserDefaults] objectForKey:[@"soft." stringByAppendingString:h.key]];
                    h.kind = @"soft"; h.service = nil; val[@"bright"] = old ?: @100;
                }
                h.val = val; h.max = max;
            }
            [self applySoft]; [self sendScreens]; [self setKeys:NO];
        });
    });
}
- (void)readAppleScreens { float v; for (HushScreen *h in screens) if ([h.kind isEqualToString:@"apple"] && pGetBright && pGetBright(h.did, &v) == 0) h.val[@"bright"] = @(v * 100); }
- (void)sendScreens {
    NSMutableArray *a = [NSMutableArray array];
    for (HushScreen *h in screens) { NSMutableDictionary *d = [NSMutableDictionary dictionaryWithDictionary:h.val]; d[@"key"] = h.key; d[@"name"] = h.name; d[@"kind"] = h.kind; d[@"builtin"] = @((BOOL)(CGDisplayIsBuiltin(h.did) != 0)); d[@"focus"] = @((BOOL)(h.did == [self targetScreen])); [a addObject:d]; }
    [self cmd:@"screens" args:@{ @"list": a }];
}
- (void)applySoft {
    NSMutableDictionary *n = [NSMutableDictionary dictionary];
    for (HushScreen *h in screens) if ([h.kind isEqualToString:@"soft"]) { double v = [h.val[@"bright"] doubleValue]; if (v < 99.5) n[@(h.did)] = @(0.12 + 0.88 * v / 100); }   // never fully black
    if ([n isEqualToDictionary:softDim]) return;
    softDim = n; [self cmd:@"redraw" args:@{}];
}
- (HushScreen *)screenKeyed:(NSString *)k { for (HushScreen *h in screens) if ([h.key isEqualToString:k]) return h; return nil; }
- (void)setScreen:(NSString *)key ctl:(NSString *)c to:(double)v {
    HushScreen *h = [self screenKeyed:key]; if (!h || !h.val[c]) return;
    v = MAX(0, MIN(100, v)); h.val[c] = @(v);
    if ([h.kind isEqualToString:@"apple"]) { if (pSetBright) pSetBright(h.did, (float)MAX(0.01, v / 100)); }
    else if ([h.kind isEqualToString:@"soft"]) { [[NSUserDefaults standardUserDefaults] setDouble:v forKey:[@"soft." stringByAppendingString:key]]; [self performSelector:@selector(applySoft) withObject:nil afterDelay:0]; }
    else if (h.service) {
        // while a slider moves, only the newest value matters: older ones that were not sent yet are replaced
        pending[[NSString stringWithFormat:@"%@/%@", key, c]] = @[h.service, @(ControlCode(c)), @((int)lround(v * [h.max[c] doubleValue] / 100))];
        [self flush];
    }
}
- (void)flush {
    if (flushing || !pending.count) return;
    NSArray *jobs = [pending allValues]; [pending removeAllObjects]; flushing = YES;
    dispatch_async(ddc, ^{
        for (NSArray *j in jobs) MonitorSet(j[0], [j[1] intValue], [j[2] intValue]);
        dispatch_async(dispatch_get_main_queue(), ^{ self->flushing = NO; [self flush]; });
    });
}

// ---------------------------------------------------------------- brightness and volume keys
- (BOOL)hasApple { for (HushScreen *h in screens) if ([h.kind isEqualToString:@"apple"]) return YES; return NO; }
// Matching the Mac's own display only means watching it, so that mode needs no keys and no permission unless the lid is closed.
- (BOOL)needKeys { return wantKeys || oneAtATime || (matchAll && screens.count && ![self hasApple]); }
- (void)watchBrightness {
    [followTimer invalidate]; followTimer = nil; if (!matchAll) return;
    followTimer = [NSTimer timerWithTimeInterval:0.35 target:self selector:@selector(followMac) userInfo:nil repeats:YES]; followTimer.tolerance = 0.1;
    [[NSRunLoop mainRunLoop] addTimer:followTimer forMode:NSRunLoopCommonModes];
}
- (void)followMac {
    if (screens.count < 2) return;
    float v;
    for (HushScreen *h in screens) if ([h.kind isEqualToString:@"apple"] && pGetBright && pGetBright(h.did, &v) == 0 && fabs(v * 100 - [h.val[@"bright"] doubleValue]) > 0.4) { [self readAppleScreens]; [self sendScreens]; return; }
}
// The screen in use: the last one clicked, or the one with the window of the app you switched to
- (CGDirectDisplayID)screenAt:(NSPoint)p { for (NSScreen *s in [NSScreen screens]) if (NSPointInRect(p, s.frame)) return ScreenID(s); return 0; }
- (CGDirectDisplayID)targetScreen {
    for (HushScreen *h in screens) if (h.did == focusScreen) return focusScreen;   // still connected
    return [self screenAt:[NSEvent mouseLocation]];
}
- (void)useScreen:(CGDirectDisplayID)d { if (!d || d == focusScreen) return; focusScreen = d; if (panel.visible) [self sendScreens]; }
- (void)clickedSomewhere { if ([focusBuilt isEqualToString:@"window"]) { [self noteClick:[NSEvent mouseLocation]]; [self performSelector:@selector(moveFocus) withObject:nil afterDelay:0.02]; } clickedAt = [NSDate timeIntervalSinceReferenceDate]; [self useScreen:[self screenAt:[NSEvent mouseLocation]]]; }
- (void)appSwitched {
    if ([NSDate timeIntervalSinceReferenceDate] - clickedAt < 0.8) return;   // it came from a click, which already says which screen
    NSRect f = [self frontWindow]; if (!NSIsEmptyRect(f)) [self useScreen:[self screenAt:NSMakePoint(NSMidX(f), NSMidY(f))]];
}
- (void)setKeys:(BOOL)ask {
    if (![self needKeys]) {
        if (tap) { CGEventTapEnable(tap, false); CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, kCFRunLoopCommonModes); CFRelease(tapSource); CFMachPortInvalidate(tap); CFRelease(tap); tap = NULL; tapSource = NULL; }
        return;
    }
    if (tap) { if (!CGEventTapIsEnabled(tap)) CGEventTapEnable(tap, true); return; }
    if (!AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{ (__bridge NSString *)kAXTrustedCheckOptionPrompt: @(ask) })) return;   // health tries again, so it starts working once allowed
    tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault, CGEventMaskBit(14) | CGEventMaskBit(kCGEventKeyDown), KeyTap, NULL);
    if (!tap) return;
    tapSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0);
    CFRunLoopAddSource(CFRunLoopGetMain(), tapSource, kCFRunLoopCommonModes); CGEventTapEnable(tap, true);
}
- (void)tapStopped { if (tap) CGEventTapEnable(tap, true); }
// Returns YES when Hush dealt with the key, so macOS should not. Every key that is not brightness or volume passes straight through.
- (BOOL)mediaKey:(int)k fine:(BOOL)fine {
    double by = fine ? 100.0 / 64 : 100.0 / 16;
    if (k == 2 || k == 3) {
        if (matchAll) {
            if ([self hasApple]) return NO;   // macOS moves its own display and the others follow it
            BOOL any = NO; double v = -1;
            for (HushScreen *h in screens) if (h.val[@"bright"]) { if (v < 0) v = [h.val[@"bright"] doubleValue] + (k == 2 ? by : -by); [self step:h ctl:@"bright" to:v label:@"Brightness"]; any = YES; }
            return any;
        }
        if (!oneAtATime) return NO;
        CGDirectDisplayID d = [self targetScreen];
        for (HushScreen *h in screens) if (h.did == d) {
            if ([h.kind isEqualToString:@"apple"]) { [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(learnHudPlace) object:nil]; [self performSelector:@selector(learnHudPlace) withObject:nil afterDelay:0.4]; }
            if (!h.val[@"bright"] || [h.kind isEqualToString:@"apple"]) return NO;   // macOS already does this one well
            [self step:h ctl:@"bright" to:[h.val[@"bright"] doubleValue] + (k == 2 ? by : -by) label:@"Brightness"]; return YES;
        }
        return NO;
    }
    if (!wantKeys) return NO;
    NSString *spk = MonitorSpeaker(); if (!spk) return NO;
    HushScreen *h = nil; int n = 0;
    for (HushScreen *x in screens) if (x.val[@"volume"] && [x.kind isEqualToString:@"ddc"]) { n++; if (!h || [x.name isEqualToString:spk]) h = x; }
    if (!h || (n > 1 && ![h.name isEqualToString:spk])) return NO;
    double v = [h.val[@"volume"] doubleValue]; NSNumber *was = mutedAt[h.key];
    if (k == 7) { if (was) { [mutedAt removeObjectForKey:h.key]; v = was.doubleValue; } else { mutedAt[h.key] = @(v); v = 0; } }
    else { if (was) v = was.doubleValue; [mutedAt removeObjectForKey:h.key]; v += k == 0 ? by : -by; }
    [self step:h ctl:@"volume" to:v label:@"Volume"]; return YES;
}
- (void)step:(HushScreen *)h ctl:(NSString *)c to:(double)v label:(NSString *)t {
    v = MAX(0, MIN(100, v)); [self setScreen:h.key ctl:c to:v]; [self sendScreens]; [self hud:c value:v on:h.did];
}
// Same size, place and layout as the macOS slider, in Hush colours so you can tell who is in control
- (void)buildHud {
    const double W = 308, H = 66; NSRect all = NSMakeRect(0, 0, W, H);
    hud = [[HushPanel alloc] initWithContentRect:all styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
    hud.releasedWhenClosed = NO; hud.opaque = NO; hud.backgroundColor = [NSColor clearColor]; hud.hidesOnDeactivate = NO; hud.ignoresMouseEvents = YES; hud.level = NSStatusWindowLevel + 3;
    hud.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorStationary;
    NSView *body = [[NSView alloc] initWithFrame:all];
    hudIcon = [[NSImageView alloc] initWithFrame:NSMakeRect(18, 15, 36, 36)]; hudIcon.contentTintColor = [NSColor colorWithSRGBRed:0.90 green:0.82 blue:0.76 alpha:1]; [body addSubview:hudIcon];
    hudMeter = [[HushMeter alloc] initWithFrame:NSMakeRect(62, 31, 214, 4)]; [body addSubview:hudMeter];
    NSColor *plum = [NSColor colorWithSRGBRed:0.153 green:0.137 blue:0.169 alpha:1]; NSView *back = nil;
    Class glass = NSClassFromString(@"NSGlassEffectView");   // macOS 26 and later
    if (glass && [glass instancesRespondToSelector:NSSelectorFromString(@"setCornerRadius:")] && [glass instancesRespondToSelector:NSSelectorFromString(@"setTintColor:")] && [glass instancesRespondToSelector:NSSelectorFromString(@"setContentView:")]) {
        @try {
            back = [(NSView *)[glass alloc] initWithFrame:all]; [back setValue:@(H / 2) forKey:@"cornerRadius"];
            [back setValue:[plum colorWithAlphaComponent:0.72] forKey:@"tintColor"]; [back setValue:body forKey:@"contentView"];
        } @catch (NSException *e) { back = nil; [body removeFromSuperview]; }
    }
    if (!back) { body.wantsLayer = YES; body.layer.cornerRadius = H / 2; body.layer.backgroundColor = [[plum colorWithAlphaComponent:0.96] CGColor]; back = body; }
    back.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    hud.contentView = back;
}
- (void)hud:(NSString *)c value:(double)v on:(CGDirectDisplayID)d {
    NSScreen *s = [NSScreen mainScreen]; for (NSScreen *x in [NSScreen screens]) if (ScreenID(x) == d) s = x;
    if (!hud) [self buildHud];
    BOOL vol = [c isEqualToString:@"volume"];
    NSString *sym = !vol ? @"sun.max" : v < 0.5 ? @"speaker.slash" : v < 34 ? @"speaker.wave.1" : v < 67 ? @"speaker.wave.2" : @"speaker.wave.3";
    NSImage *i = [NSImage imageWithSystemSymbolName:sym accessibilityDescription:vol ? @"Volume" : @"Brightness"];
    hudIcon.image = [i imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:22 weight:NSFontWeightMedium]]; hudMeter.value = v;
    NSNumber *in = [[NSUserDefaults standardUserDefaults] objectForKey:@"hudFromRight"];   // learned from the macOS slider, see below
    double mid = NSMaxX(s.frame) - (in ? in.doubleValue : 10 + 154); mid = MAX(NSMinX(s.frame) + 164, MIN(NSMaxX(s.frame) - 164, mid));
    [hud setFrameOrigin:NSMakePoint(round(mid - 154), NSMaxY(s.visibleFrame) - 10 - 66)];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *x) { x.duration = 0; self->hud.animator.alphaValue = 1; } completionHandler:nil];
    [hud orderFrontRegardless];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideHud) object:nil]; [self performSelector:@selector(hideHud) withObject:nil afterDelay:1.4];
}
- (void)hideHud {
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *x) { x.duration = 0.25; self->hud.animator.alphaValue = 0; } completionHandler:^{ if (self->hud.alphaValue < 0.05) [self->hud orderOut:nil]; }];
}
// macOS puts its slider under the menu bar icon it belongs to, which differs from Mac to Mac.
// When macOS shows its own, note how far from the right edge it sits and use the same place next time.
- (void)learnHudPlace {
    double top = [[[NSScreen screens] firstObject] frame].size.height;
    for (NSDictionary *w in CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID))) {
        CGRect r; if ([w[(__bridge NSString *)kCGWindowLayer] intValue] <= 0 || [w[(__bridge NSString *)kCGWindowAlpha] doubleValue] < 0.05) continue;
        if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(__bridge NSString *)kCGWindowBounds], &r)) continue;
        if (r.size.width < 280 || r.size.width > 420 || r.size.height < 56 || r.size.height > 150) continue;
        NSString *app = [[NSRunningApplication runningApplicationWithProcessIdentifier:[w[(__bridge NSString *)kCGWindowOwnerPID] intValue]] bundleIdentifier];
        if (![app isEqualToString:@"com.apple.controlcenter"] && ![app isEqualToString:@"com.apple.OSDUIHelper"]) continue;
        NSPoint m = NSMakePoint(r.origin.x + r.size.width / 2, top - r.origin.y - r.size.height / 2);
        for (NSScreen *s in [NSScreen screens]) if (NSPointInRect(m, s.frame) && NSMaxY(s.frame) - m.y < 140) { [[NSUserDefaults standardUserDefaults] setDouble:NSMaxX(s.frame) - m.x forKey:@"hudFromRight"]; return; }
    }
}

// ---------------------------------------------------------------- staying available
- (BOOL)iconHidden {   // no room in the menu bar, or parked behind the camera notch
    NSWindow *w = item.button.window; if (!w || w.frame.size.width < 2) return YES;
    double mid = NSMidX(w.frame);
    for (NSScreen *s in [NSScreen screens]) if (mid >= NSMinX(s.frame) && mid <= NSMaxX(s.frame) && NSMaxY(w.frame) > NSMinY(s.frame) && NSMinY(w.frame) < NSMaxY(s.frame)) {
        NSRect l = s.auxiliaryTopLeftArea, r = s.auxiliaryTopRightArea;
        return NSEqualPoints(s.frame.origin, NSZeroPoint) && l.size.width > 0 && r.size.width > 0 && mid > NSMaxX(l) && mid < NSMinX(r);
    }
    return YES;
}
- (void)health {
    if (!item.visible) item.visible = YES;
    iconMissing = [self iconHidden] ? iconMissing + 1 : 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (iconMissing >= 2 && now - iconRebuilt > 300) { iconRebuilt = now; [[NSStatusBar systemStatusBar] removeStatusItem:item]; [self buildStatusItem]; [self cmd:@"refresh" args:@{}]; }
    [self setDock]; [self setKeys:NO];
}
- (void)setDock {
    NSInteger want = wantDock || iconMissing >= 2 ? NSApplicationActivationPolicyRegular : NSApplicationActivationPolicyAccessory;
    if ([NSApp activationPolicy] == want) return;
    BOOL open = panel.visible; [NSApp setActivationPolicy:want]; if (open) [panel orderFrontRegardless];
}
- (void)buildMainMenu {   // needed in the Dock, and for copy and paste in the text boxes
    NSMenu *bar = [[NSMenu alloc] init], *app = [[NSMenu alloc] initWithTitle:@"Hush"], *edit = [[NSMenu alloc] initWithTitle:@"Edit"];
    [app addItemWithTitle:@"Open Hush" action:@selector(showPanel) keyEquivalent:@"o"].target = self;
    [app addItemWithTitle:@"Quit Hush" action:@selector(menuQuit) keyEquivalent:@"q"].target = self;
    [edit addItemWithTitle:@"Undo" action:NSSelectorFromString(@"undo:") keyEquivalent:@"z"]; [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"]; [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"]; [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    for (NSMenu *m in @[app, edit]) { NSMenuItem *i = [[NSMenuItem alloc] initWithTitle:m.title action:NULL keyEquivalent:@""]; i.submenu = m; [bar addItem:i]; }
    [NSApp setMainMenu:bar];
}
// A tiny shell waits for this process to end. If Hush went without saying goodbye, it opens it again.
// It gives up when Hush lasted under a minute, so a broken version cannot keep restarting.
- (void)setGuard {
    if (!wantGuard) { if (guardPid) { kill(guardPid, SIGKILL); waitpid(guardPid, NULL, 0); guardPid = 0; } return; }
    if (guardPid || !runMark) return;
    const char *script = [[NSString stringWithContentsOfURL:[[NSBundle mainBundle] URLForResource:@"guard" withExtension:@"sh"] encoding:NSUTF8StringEncoding error:nil] UTF8String]; if (!script) return;
    char me[16]; snprintf(me, sizeof me, "%d", getpid());
    char *argv[] = { "/bin/sh", "-c", (char *)script, "hush-guard", me, (char *)[[[NSBundle mainBundle] bundlePath] fileSystemRepresentation], (char *)[runMark.path fileSystemRepresentation], NULL };
    posix_spawnattr_t at; posix_spawnattr_init(&at); sigset_t def; sigemptyset(&def); sigaddset(&def, SIGTERM);
    posix_spawnattr_setsigdefault(&at, &def); posix_spawnattr_setflags(&at, POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF);
    if (posix_spawn(&guardPid, "/bin/sh", NULL, &at, argv, environ) != 0) guardPid = 0;
    posix_spawnattr_destroy(&at);
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)w {   // the page crashed: load it again
    if (w == web) webReady = NO; else cardReady = NO;
    NSURL *page = [[NSBundle mainBundle] URLForResource:w == web ? @"ui" : @"card" withExtension:@"html"];
    if (page) [w loadFileURL:page allowingReadAccessToURL:[page URLByDeletingLastPathComponent]];
}

// ---------------------------------------------------------------- menu bar item
- (void)buildStatusItem {
    item = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    item.autosaveName = @"HushMenu"; item.behavior = 0; item.visible = YES;   // it cannot be dragged away, and macOS remembers its place
    NSImage *i = [NSImage imageWithSystemSymbolName:@"sun.haze.fill" accessibilityDescription:@"Hush"];
    if (!i) i = [NSImage imageWithSystemSymbolName:@"moon.fill" accessibilityDescription:@"Hush"];
    if (i) { i.template = YES; item.button.image = i; } else item.button.title = @"Hush";
    item.button.toolTip = @"Hush. Scroll here to dim, right-click for scenes.";
    item.button.target = self; item.button.action = @selector(clicked);
    [item.button sendActionOn:NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp];
    if (!scrollMonitor) scrollMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskScrollWheel handler:^NSEvent *(NSEvent *e) {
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
    [m addItemWithTitle:@"Filter and focus on or off" action:@selector(menuToggle) keyEquivalent:@""].target = self;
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
- (NSScreen *)iconScreen { return ([self iconHidden] ? nil : item.button.window.screen) ?: [NSScreen mainScreen]; }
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
        if ([self iconHidden]) b = NSMakeRect(NSMaxX(v), 0, 0, 0);   // no icon to hang from: top right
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
    else if ([c isEqualToString:@"accessSettings"]) { [self setKeys:YES]; [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]]; }
    else if ([c isEqualToString:@"displaySettings"]) [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.Displays-Settings.extension"]];
    else if ([c isKindOfClass:[NSString class]]) [self cmd:c args:[b[@"args"] isKindOfClass:[NSDictionary class]] ? b[@"args"] : @{}];
}

// ---------------------------------------------------------------- quote card
- (HushWeb *)webIn:(NSView *)root page:(NSString *)name {
    WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
    [cfg.userContentController addScriptMessageHandler:self name:@"hush"];
    HushWeb *w = [[HushWeb alloc] initWithFrame:root.bounds configuration:cfg];
    w.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    w.navigationDelegate = self;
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
    [self saveSpot:w.frame kind:[self kindOf:w] on:s]; [self allow:@[] for:w on:s];
}
- (void)adoptOldSpot {   // version 1.0 kept one top left corner for all displays
    NSUserDefaults *u = [NSUserDefaults standardUserDefaults]; NSString *old = [u stringForKey:@"cardSpot"]; if (!old) return;
    NSPoint p = NSPointFromString(old);
    for (NSScreen *s in [NSScreen screens]) if (NSPointInRect(p, s.frame)) { NSSize z = [self cardSizeOn:s]; [self saveSpot:NSMakeRect(p.x, p.y - z.height, z.width, z.height) kind:@"card" on:s]; break; }
    [u removeObjectForKey:@"cardSpot"];
}

// Desktop widgets are ordinary windows below level 0. Only their owner, level and frame are read, which needs no permission.
- (NSArray *)widgetFrames { return [self widgetFrames:NULL]; }
- (NSArray *)widgetFrames:(int *)lowest {   // lowest: lowered to the level of the widget furthest back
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
        if (!backdrop && lowest) *lowest = MIN(*lowest, [w[(__bridge NSString *)kCGWindowLayer] intValue]);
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
// Things you dropped the window on with Option held, kept per display and relative to it
- (NSArray *)allowedFor:(NSWindow *)w on:(NSScreen *)s {
    NSArray *a = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:[@"force." stringByAppendingString:[self kindOf:w]]] objectForKey:[self keyOf:s]];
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
    NSUserDefaults *u = [NSUserDefaults standardUserDefaults]; NSString *key = [@"force." stringByAppendingString:[self kindOf:w]];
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
    q[@"force"] = @((BOOL)(([NSEvent modifierFlags] & NSEventModifierFlagOption) != 0));   // hold Option to leave it on a widget
    NSDictionary *a = [self parse:@"drop" with:q];
    if (![a isKindOfClass:[NSDictionary class]]) return;
    NSRect to = [self rect:a[@"to"]];
    [self allow:a[@"allow"] for:w on:s];
    if (NSEqualSizes(to.size, z)) [self saveSpot:to kind:[self kindOf:w] on:s];
    [self move:w to:to];
    [self placeSoon:0.3];   // look once more, in case a widget was still settling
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

static CGEventRef KeyTap(CGEventTapProxy proxy, CGEventType type, CGEventRef ev, void *ctx) {
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) { [hush tapStopped]; return ev; }
    CGEventFlags f = CGEventGetFlags(ev); BOOL fine = (f & kCGEventFlagMaskShift) && (f & kCGEventFlagMaskAlternate); int key = -1;
    if (type == kCGEventKeyDown) {
        int64_t c = CGEventGetIntegerValueField(ev, kCGKeyboardEventKeycode);
        if (c == 144) key = 2; else if (c == 145) key = 3; else return ev;   // only the two brightness keys, nothing you type
    } else {
        NSEvent *e = [NSEvent eventWithCGEvent:ev]; if (!e || e.type != 14 || e.subtype != 8) return ev;
        int k = (int)((e.data1 & 0xFFFF0000) >> 16); if (((e.data1 & 0xFF00) >> 8) != 0x0A) return ev;
        if (k == 0 || k == 1 || k == 2 || k == 3 || k == 7) key = k; else return ev;
    }
    return [hush mediaKey:key fine:fine] ? NULL : ev;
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
