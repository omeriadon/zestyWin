//
//  zestyWin.m
//  zestyWin
//
//  Created by Wolfgang Baird on 9/14/15.
//  Copyright © 2015 - 2016 Wolfgang Baird. All rights reserved.
//

@import AppKit;
@import QuartzCore;
#import <objc/runtime.h>
#import <math.h>

@interface ZestyBackgroundEffectView : NSVisualEffectView
@end

@implementation ZestyBackgroundEffectView

- (NSView *)hitTest:(NSPoint)point {
    return nil;
}

@end

@interface ZestyTintView : NSView
@end

@implementation ZestyTintView

- (NSView *)hitTest:(NSPoint)point {
    return nil;
}

@end

@interface zestyWin : NSObject
- (BOOL)zest_isSystemSettingsExtensionProcess;
- (void)zest_addEffectsToExistingWindows;
@end

zestyWin                *plugin;
static NSUserDefaults   *sharedPrefs = nil;
static NSDictionary     *sharedDict = nil;
static void             *backgroundEffect = &backgroundEffect;
static void             *deferredCleanupPending = &deferredCleanupPending;
static void             *deferredDynamicCleanupPending = &deferredDynamicCleanupPending;
static void             *clearedUIKitBackground = &clearedUIKitBackground;
static void             *suppressesLayerBackground = &suppressesLayerBackground;
static void             *suppressesLayerOpacity = &suppressesLayerOpacity;
static void             *calendarGridOverlay = &calendarGridOverlay;
static IMP              originalLayerSetBackgroundColor = NULL;
static IMP              originalLayerSetOpacity = NULL;
static NSColor          *windowTintColor = nil;
// Holds a hex colour and an opacity, like "#000000 0.3". Kept in the tweaks
// folder because sandboxed apps can read it there.
static NSString *const  windowTintPath = @"/private/var/ammonia/core/tweaks/.window-tint";
static NSString *const  windowTintNotification = @"com.omeriadon.windowTint.changed";

static void zest_reloadWindowTint(void) {
    windowTintColor = nil;
    NSString *text = [NSString stringWithContentsOfFile:windowTintPath encoding:NSUTF8StringEncoding error:nil];
    NSArray<NSString *> *parts = [[text componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
        filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    if (parts.count < 2) {
        return;
    }

    unsigned int rgb = 0;
    NSString *hex = [parts[0] stringByReplacingOccurrencesOfString:@"#" withString:@""];
    double opacity = MIN(parts[1].doubleValue, 1.0);
    if (![[NSScanner scannerWithString:hex] scanHexInt:&rgb] || opacity <= 0.0) {
        return;
    }

    windowTintColor = [NSColor colorWithSRGBRed:((rgb >> 16) & 0xFF) / 255.0
                                          green:((rgb >> 8) & 0xFF) / 255.0
                                           blue:(rgb & 0xFF) / 255.0
                                          alpha:opacity];
}

// A solid colour over the blur, under the window's content.
static void zest_applyWindowTint(NSView *effectView) {
    ZestyTintView *tintView = nil;
    for (NSView *subview in effectView.subviews) {
        if ([subview isKindOfClass:[ZestyTintView class]]) {
            tintView = (ZestyTintView *)subview;
        }
    }

    if (windowTintColor == nil) {
        [tintView removeFromSuperview];
        return;
    }

    if (tintView == nil) {
        tintView = [[ZestyTintView alloc] initWithFrame:effectView.bounds];
        tintView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        tintView.wantsLayer = YES;
        [effectView addSubview:tintView];
    }
    tintView.layer.backgroundColor = windowTintColor.CGColor;
}

static void zest_layerSetBackgroundColor(CALayer *layer, SEL selector, CGColorRef color) {
    if (objc_getAssociatedObject(layer, suppressesLayerBackground) != nil) {
        color = NULL;
    }

    ((void (*)(id, SEL, CGColorRef))originalLayerSetBackgroundColor)(layer, selector, color);
}

static void zest_layerSetOpacity(CALayer *layer, SEL selector, float opacity) {
    if (objc_getAssociatedObject(layer, suppressesLayerOpacity) != nil) {
        opacity = 0.0f;
    }

    ((void (*)(id, SEL, float))originalLayerSetOpacity)(layer, selector, opacity);
}

static void zest_installLayerHooks(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Method backgroundMethod = class_getInstanceMethod(CALayer.class, @selector(setBackgroundColor:));
        originalLayerSetBackgroundColor = method_setImplementation(backgroundMethod,
                                                                    (IMP)zest_layerSetBackgroundColor);

        Method opacityMethod = class_getInstanceMethod(CALayer.class, @selector(setOpacity:));
        originalLayerSetOpacity = method_setImplementation(opacityMethod, (IMP)zest_layerSetOpacity);
    });
}

static id zest_invokeObject(id target, SEL selector) {
    if (target == nil || ![target respondsToSelector:selector]) {
        return nil;
    }

    IMP implementation = [target methodForSelector:selector];
    return ((id (*)(id, SEL))implementation)(target, selector);
}

static void zest_invokeObjectArgument(id target, SEL selector, id argument) {
    if (target == nil || ![target respondsToSelector:selector]) {
        return;
    }

    IMP implementation = [target methodForSelector:selector];
    ((void (*)(id, SEL, id))implementation)(target, selector, argument);
}

static void zest_invokeBooleanArgument(id target, SEL selector, BOOL argument) {
    if (target == nil || ![target respondsToSelector:selector]) {
        return;
    }

    IMP implementation = [target methodForSelector:selector];
    ((void (*)(id, SEL, BOOL))implementation)(target, selector, argument);
}

static id zest_invokeCGFloatArgument(id target, SEL selector, CGFloat argument) {
    if (target == nil || ![target respondsToSelector:selector]) {
        return nil;
    }

    IMP implementation = [target methodForSelector:selector];
    return ((id (*)(id, SEL, CGFloat))implementation)(target, selector, argument);
}

static CGRect zest_invokeRect(id target, SEL selector) {
    if (target == nil || ![target respondsToSelector:selector]) {
        return CGRectZero;
    }

    IMP implementation = [target methodForSelector:selector];
    return ((CGRect (*)(id, SEL))implementation)(target, selector);
}

@implementation zestyWin

+ (zestyWin*) sharedInstance
{
    static zestyWin* plugin = nil;
    if (plugin == nil)
        plugin = [[zestyWin alloc] init];
    return plugin;
}

+ (void)load {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[zestyWin sharedInstance] zest_start];
    });
}

- (void)zest_start {
    NSAssert([NSThread isMainThread], @"zestyWin must initialize on the main thread");

    plugin = self;
    [self zest_initializePrefs];

    NSString *bundleIdentifier = [[NSBundle mainBundle] bundleIdentifier];
    NSNumber *bundlePreference = bundleIdentifier.length > 0 ? sharedDict[bundleIdentifier] : nil;
    if (bundlePreference != nil && !bundlePreference.boolValue) {
        return;
    }

    zest_installLayerHooks();
    zest_reloadWindowTint();
    [NSDistributedNotificationCenter.defaultCenter addObserverForName:windowTintNotification
                                                               object:nil
                                                                queue:NSOperationQueue.mainQueue
                                                           usingBlock:^(__unused NSNotification *notification) {
        zest_reloadWindowTint();
        [self zest_addEffectsToExistingWindows];
    }];

    NSNotificationCenter *notificationCenter = [NSNotificationCenter defaultCenter];
    [notificationCenter addObserver:self
                           selector:@selector(zest_WindowDidBecomeKey:)
                               name:NSWindowDidBecomeKeyNotification
                             object:nil];
    [notificationCenter addObserver:self
                           selector:@selector(zest_applicationDidFinishLaunching:)
                               name:NSApplicationDidFinishLaunchingNotification
                             object:nil];
    [notificationCenter addObserver:self
                           selector:@selector(zest_windowDidUpdate:)
                               name:NSWindowDidUpdateNotification
                             object:nil];
    [self zest_addEffectsToExistingWindows];
    [self zest_scheduleDeferredDynamicCleanup];

    NSOperatingSystemVersion osVersion = [[NSProcessInfo processInfo] operatingSystemVersion];
    NSLog(@"macOS %ld.%ld, zestyWin loaded...", (long)osVersion.majorVersion, (long)osVersion.minorVersion);
}

- (void)zest_applicationDidFinishLaunching:(NSNotification *)notification {
    [self zest_addEffectsToExistingWindows];
    [self zest_scheduleDeferredDynamicCleanup];
}

- (void)zest_addEffectsToExistingWindows {
    NSApplication *application = NSApp;
    if (application == nil) {
        return;
    }

    for (NSWindow *window in application.windows) {
        [self zest_addVisualEffectView:window];
    }
}

- (void)zest_WindowDidBecomeKey:(NSNotification *)notification {
    [plugin zest_addVisualEffectView:[notification object]];
}

- (void)zest_windowDidUpdate:(NSNotification *)notification {
    NSWindow *window = notification.object;
    [self zest_addVisualEffectView:window];
}

- (BOOL)zest_shouldInstallEffectInCurrentProcess {
    NSURL *bundleURL = NSBundle.mainBundle.bundleURL;
    NSString *extension = bundleURL.pathExtension.lowercaseString;
    if ([extension isEqualToString:@"appex"] || [extension isEqualToString:@"xpc"]) {
        return [self zest_isSystemSettingsExtensionProcess];
    }

    NSString *path = bundleURL.path;
    return ![path containsString:@"/XPCServices/"] &&
           ![path containsString:@"/ExtensionKit/Extensions/"];
}

- (BOOL)zest_shouldProcessWindow:(NSWindow *)window {
    if (window == nil || window.level >= NSMainMenuWindowLevel) {
        return NO;
    }

    NSString *className = NSStringFromClass(window.class);
    if ([className containsString:@"Menu"] ||
        [className containsString:@"StatusBar"] ||
        [className containsString:@"Popover"]) {
        return NO;
    }

    // Settings panes live in untitled _EXSceneWindow instances. Restrict the
    // exception to system Settings extensions so transient UI stays untouched.
    if ([self zest_isSystemSettingsExtensionProcess]) {
        return YES;
    }

    if ((window.collectionBehavior & NSWindowCollectionBehaviorTransient) != 0) {
        return NO;
    }

    NSWindowStyleMask styleMask = window.styleMask;
    BOOL isDocumentWindow = (styleMask & NSWindowStyleMaskTitled) != 0;
    BOOL isFullScreenWindow = (styleMask & NSWindowStyleMaskFullScreen) != 0;
    return isDocumentWindow || isFullScreenWindow;
}

- (void)zest_suppressBackgroundForLayer:(CALayer *)layer {
    if (layer == nil) {
        return;
    }

    objc_setAssociatedObject(layer, suppressesLayerBackground, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (layer.backgroundColor != nil) {
        layer.backgroundColor = nil;
    }
}

- (void)zest_suppressOpacityForLayer:(CALayer *)layer {
    if (layer == nil) {
        return;
    }

    objc_setAssociatedObject(layer, suppressesLayerOpacity, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (layer.opacity != 0.0f) {
        layer.opacity = 0.0f;
    }
}

- (BOOL)zest_layer:(CALayer *)layer fillsSize:(CGSize)size {
    if (size.width <= 0.0 || size.height <= 0.0) {
        return NO;
    }

    CGSize layerSize = layer.bounds.size;
    return layerSize.width >= size.width * 0.75 && layerSize.height >= size.height * 0.75;
}

- (void)zest_clearBackgroundSublayersOfLayer:(CALayer *)parentLayer size:(CGSize)size {
    for (CALayer *sublayer in parentLayer.sublayers.copy) {
        if (![self zest_layer:sublayer fillsSize:size] || sublayer.contents != nil) {
            continue;
        }

        NSString *className = NSStringFromClass(sublayer.class);
        if ([className isEqualToString:@"CALayer"] && sublayer.backgroundColor != nil) {
            [self zest_suppressBackgroundForLayer:sublayer];
            continue;
        }

        if (![className isEqualToString:@"CALayer"] || sublayer.delegate != nil ||
            sublayer.sublayers.count == 0) {
            continue;
        }

        BOOL containsOnlyGradientLayers = YES;
        for (CALayer *childLayer in sublayer.sublayers) {
            if (![childLayer isKindOfClass:[CAGradientLayer class]] || childLayer.contents != nil) {
                containsOnlyGradientLayers = NO;
                break;
            }
        }

        if (containsOnlyGradientLayers) {
            [self zest_suppressOpacityForLayer:sublayer];
        }
    }
}

- (BOOL)zest_shouldClearScrollView:(NSScrollView *)scrollView {
    NSView *documentView = scrollView.documentView;
    if ([documentView isKindOfClass:[NSTextView class]]) {
        return [NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.Notes"];
    }

    NSString *documentClassName = NSStringFromClass(documentView.class);
    if ([documentClassName containsString:@"WK"] || [documentClassName containsString:@"WebView"]) {
        return NO;
    }

    return YES;
}

- (void)zest_installCalendarGridForLayer:(CALayer *)layer {
    CAReplicatorLayer *replicator = objc_getAssociatedObject(layer, calendarGridOverlay);
    if (replicator == nil) {
        replicator = [CAReplicatorLayer layer];
        CALayer *line = [CALayer layer];
        line.backgroundColor = [NSColor.separatorColor colorWithAlphaComponent:0.45].CGColor;
        [replicator addSublayer:line];
        [layer addSublayer:replicator];
        objc_setAssociatedObject(layer, calendarGridOverlay, replicator,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else if (replicator.superlayer != layer) {
        [layer addSublayer:replicator];
    }

    CGFloat hourHeight = CGRectGetHeight(layer.bounds) / 24.0;
    replicator.frame = layer.bounds;
    replicator.instanceCount = 25;
    replicator.instanceTransform = CATransform3DMakeTranslation(0.0, hourHeight, 0.0);
    replicator.sublayers.firstObject.frame = CGRectMake(0.0, 0.0,
                                                        CGRectGetWidth(layer.bounds), 0.5);
}

- (void)zest_clearTargetApplicationBackgroundInView:(NSView *)view {
    NSString *bundleIdentifier = NSBundle.mainBundle.bundleIdentifier;
    NSString *className = NSStringFromClass(view.class);

    if ([bundleIdentifier isEqualToString:@"com.apple.Notes"]) {
        if ([className isEqualToString:@"_NSScrollViewContentBackgroundView"]) {
            view.hidden = YES;
        } else if ([view isKindOfClass:[NSTextView class]]) {
            NSTextView *textView = (NSTextView *)view;
            textView.drawsBackground = NO;
            textView.backgroundColor = NSColor.clearColor;
            [self zest_suppressBackgroundForLayer:textView.layer];
        }
        return;
    }

    if ([bundleIdentifier isEqualToString:@"com.apple.reminders"] &&
        [className isEqualToString:@"RemindersUICore.TTRMBackgroundView"]) {
        [self zest_suppressBackgroundForLayer:view.layer];
        return;
    }

    if (![bundleIdentifier isEqualToString:@"com.apple.iCal"]) {
        return;
    }

    static NSSet<NSString *> *calendarBackgroundClasses;
    static dispatch_once_t calendarClassesOnceToken;
    dispatch_once(&calendarClassesOnceToken, ^{
        calendarBackgroundClasses = [NSSet setWithArray:@[
            @"CalUICalendarContainerView",
            @"CalUIWeekContentView",
            @"CalUICanvasFrameView",
            @"CalUIDayLayerView",
            @"CalUIDayLayerGridlineView",
            @"CalUIAllDayView",
            @"CalUIDateBannerView",
            @"CalUIHardPocketView"
        ]];
    });
    if (![calendarBackgroundClasses containsObject:className]) {
        return;
    }

    [self zest_suppressBackgroundForLayer:view.layer];
    if ([className isEqualToString:@"CalUIDayLayerGridlineView"]) {
        [self zest_installCalendarGridForLayer:view.layer];
    }
}

- (void)zest_clearSystemSettingsExtensionBackgroundsInView:(NSView *)view {
    if (view == nil || [view isKindOfClass:[ZestyBackgroundEffectView class]]) {
        return;
    }

    NSString *className = NSStringFromClass(view.class);
    if ([className isEqualToString:@"_NSScrollViewContentBackgroundView"]) {
        view.hidden = YES;
        return;
    }

    [self zest_clearSwiftUIGroupBackgroundInView:view];

    if ([view isKindOfClass:[NSScrollView class]]) {
        NSScrollView *scrollView = (NSScrollView *)view;
        scrollView.drawsBackground = NO;
        scrollView.backgroundColor = NSColor.clearColor;
        scrollView.contentView.drawsBackground = NO;
        scrollView.contentView.backgroundColor = NSColor.clearColor;
        [self zest_suppressBackgroundForLayer:scrollView.layer];
        [self zest_suppressBackgroundForLayer:scrollView.contentView.layer];
        if (scrollView.documentView.layer.contents == nil) {
            [self zest_suppressBackgroundForLayer:scrollView.documentView.layer];
        }
    } else if ([view isKindOfClass:[NSClipView class]]) {
        NSClipView *clipView = (NSClipView *)view;
        clipView.drawsBackground = NO;
        clipView.backgroundColor = NSColor.clearColor;
        [self zest_suppressBackgroundForLayer:clipView.layer];
    }

    for (NSView *subview in view.subviews.copy) {
        [self zest_clearSystemSettingsExtensionBackgroundsInView:subview];
    }
}

- (BOOL)zest_isSystemSettingsExtensionProcess {
    NSURL *bundleURL = NSBundle.mainBundle.bundleURL;
    NSString *bundleIdentifier = NSBundle.mainBundle.bundleIdentifier.lowercaseString;
    NSString *path = bundleURL.path;
    return [bundleURL.pathExtension.lowercaseString isEqualToString:@"appex"] &&
           [path containsString:@"/System/Library/ExtensionKit/Extensions/"] &&
           [bundleIdentifier containsString:@"settings"];
}

- (BOOL)zest_clearUIKitView:(id)view rootSize:(CGSize)rootSize {
    NSString *className = NSStringFromClass([view class]);
    Class windowClass = NSClassFromString(@"UIWindow");
    CGRect bounds = zest_invokeRect(view, @selector(bounds));
    BOOL fillsRoot = rootSize.width > 0.0 && rootSize.height > 0.0 &&
                     CGRectGetWidth(bounds) >= rootSize.width * 0.75 &&
                     CGRectGetHeight(bounds) >= rootSize.height * 0.75;
    BOOL isTranscriptScrollView = [className isEqualToString:@"CKTranscriptCollectionView"];
    BOOL isWindow = windowClass != Nil && [view isKindOfClass:windowClass];
    BOOL isExplicitBackground = [className containsString:@"CKGradientReferenceView"];
    BOOL isRootFillView = [className isEqualToString:@"UIView"] && fillsRoot;

    BOOL shouldClearBackground = isTranscriptScrollView || isWindow ||
                                 isExplicitBackground || isRootFillView;
    if (shouldClearBackground &&
        objc_getAssociatedObject(view, clearedUIKitBackground) == nil) {
        id clearColor = zest_invokeObject(NSClassFromString(@"UIColor"), @selector(clearColor));
        id backgroundColor = clearColor;
        if (isTranscriptScrollView) {
            // Catalyst's host surface uses pixel alpha for wheel-event hit testing.
            // Retain an imperceptible alpha floor so transparent scroll regions
            // remain interactive without changing their visible material.
            backgroundColor = zest_invokeCGFloatArgument(clearColor,
                                                          @selector(colorWithAlphaComponent:),
                                                          1.0 / 255.0);
        }
        zest_invokeObjectArgument(view, @selector(setBackgroundColor:), backgroundColor);
        zest_invokeBooleanArgument(view, @selector(setOpaque:), NO);
        objc_setAssociatedObject(view, clearedUIKitBackground, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    BOOL foundTranscriptScrollView = isTranscriptScrollView;
    NSArray *subviews = zest_invokeObject(view, @selector(subviews));
    for (id subview in subviews.copy) {
        foundTranscriptScrollView |= [self zest_clearUIKitView:subview rootSize:rootSize];
    }
    return foundTranscriptScrollView;
}

- (void)zest_runDeferredDynamicCleanupWithRemainingPasses:(NSUInteger)remainingPasses {
    if (remainingPasses == 0) {
        objc_setAssociatedObject(self, deferredDynamicCleanupPending, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    BOOL isSettingsExtension = [self zest_isSystemSettingsExtensionProcess];
    if (isSettingsExtension) {
        [self zest_addEffectsToExistingWindows];
    }
    BOOL foundTranscript = [self zest_clearUIKitBackgroundsForCurrentProcess];
    BOOL isMessages =
        [NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.MobileSMS"];
    if (isMessages && foundTranscript) {
        objc_setAssociatedObject(self, deferredDynamicCleanupPending, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self zest_runDeferredDynamicCleanupWithRemainingPasses:remainingPasses - 1];
    });
}

- (void)zest_scheduleDeferredDynamicCleanup {
    BOOL isMessages =
        [NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.MobileSMS"];
    BOOL isSettingsExtension = [self zest_isSystemSettingsExtensionProcess];
    BOOL needsDynamicCleanup = isMessages || isSettingsExtension;
    if (!needsDynamicCleanup ||
        objc_getAssociatedObject(self, deferredDynamicCleanupPending) != nil) {
        return;
    }

    objc_setAssociatedObject(self, deferredDynamicCleanupPending, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [self zest_runDeferredDynamicCleanupWithRemainingPasses:isMessages ? 150 : 30];
}

- (BOOL)zest_clearUIKitBackgroundsForCurrentProcess {
    if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.MobileSMS"]) {
        return NO;
    }

    Class applicationClass = NSClassFromString(@"UIApplication");
    id application = zest_invokeObject(applicationClass, @selector(sharedApplication));
    NSArray *windows = zest_invokeObject(application, @selector(windows));
    BOOL foundTranscript = NO;
    for (id window in windows.copy) {
        CGRect bounds = zest_invokeRect(window, @selector(bounds));
        foundTranscript |= [self zest_clearUIKitView:window rootSize:bounds.size];
    }
    return foundTranscript;
}

- (void)zest_clearLargeContainerBackgroundInView:(NSView *)view {
    if ([view isKindOfClass:[NSControl class]] ||
        [view isKindOfClass:[NSVisualEffectView class]] ||
        [view isKindOfClass:[NSScrollView class]] ||
        [view isKindOfClass:[NSClipView class]] ||
        [view isKindOfClass:[NSTableRowView class]] ||
        [view isKindOfClass:[NSCollectionView class]]) {
        return;
    }

    CALayer *layer = view.layer;
    if (layer == nil || layer.contents != nil) {
        return;
    }

    NSView *rootView = view.window.contentView;
    if (rootView == nil || NSWidth(rootView.bounds) <= 0.0 || NSHeight(rootView.bounds) <= 0.0) {
        return;
    }

    NSRect frameInRoot = [view convertRect:view.bounds toView:rootView];
    BOOL spansMostOfWindowWidth = NSWidth(frameInRoot) >= NSWidth(rootView.bounds) * 0.75;
    BOOL spansMostOfWindowHeight = NSHeight(frameInRoot) >= NSHeight(rootView.bounds) * 0.75;
    if (spansMostOfWindowWidth && spansMostOfWindowHeight) {
        if (layer.backgroundColor != nil) {
            [self zest_suppressBackgroundForLayer:layer];
        }
        [self zest_clearBackgroundSublayersOfLayer:layer size:view.bounds.size];
    }
}

- (void)zest_clearDocumentBackgroundForScrollView:(NSScrollView *)scrollView {
    NSView *documentView = scrollView.documentView;
    CALayer *documentLayer = documentView.layer;
    if (documentLayer == nil || documentLayer.contents != nil) {
        return;
    }

    if (documentLayer.backgroundColor != nil) {
        [self zest_suppressBackgroundForLayer:documentLayer];
    }
    [self zest_clearBackgroundSublayersOfLayer:documentLayer size:documentView.bounds.size];
}

- (void)zest_clearSwiftUIGroupBackgroundInView:(NSView *)view {
    NSString *className = NSStringFromClass(view.class);
    if (![className containsString:@"HostingScrollView"] ||
        ![className containsString:@"PlatformGroupContainer"]) {
        return;
    }

    CGFloat viewWidth = NSWidth(view.bounds);
    for (CALayer *sublayer in view.layer.sublayers.copy) {
        CGRect frame = sublayer.frame;
        BOOL spansScrollWidth = fabs(CGRectGetMinX(frame)) < 0.5 &&
                                fabs(CGRectGetMinY(frame)) < 0.5 &&
                                fabs(CGRectGetWidth(frame) - viewWidth) < 0.5;
        if (!spansScrollWidth) {
            continue;
        }

        NSString *layerClassName = NSStringFromClass(sublayer.class);
        if ([layerClassName isEqualToString:@"CALayer"] && sublayer.backgroundColor != nil) {
            [self zest_suppressBackgroundForLayer:sublayer];
        } else if ([layerClassName containsString:@"ChameleonLayer"] && sublayer.opacity != 0.0) {
            [self zest_suppressOpacityForLayer:sublayer];
        }
    }
}

- (void)zest_clearSwiftUIFlatHostingBackgroundInView:(NSView *)view {
    NSString *className = NSStringFromClass(view.class);
    if (![className containsString:@"NSHostingView"]) {
        return;
    }

    NSArray<CALayer *> *sublayers = view.layer.sublayers.copy;
    BOOL hasDrawingSibling = NO;
    for (CALayer *sublayer in sublayers) {
        NSString *layerClassName = NSStringFromClass(sublayer.class);
        if ([layerClassName containsString:@"DrawingLayer"] || sublayer.contents != nil) {
            hasDrawingSibling = YES;
            break;
        }
    }

    if (!hasDrawingSibling) {
        return;
    }

    for (CALayer *sublayer in sublayers) {
        if (![NSStringFromClass(sublayer.class) isEqualToString:@"CALayer"] ||
            sublayer.backgroundColor == nil || sublayer.contents != nil ||
            sublayer.cornerRadius > 0.5 || CGColorGetAlpha(sublayer.backgroundColor) < 0.95) {
            continue;
        }

        CGSize size = sublayer.bounds.size;
        if (size.width >= 40.0 && size.height >= 30.0) {
            [self zest_suppressBackgroundForLayer:sublayer];
        }
    }
}

- (void)zest_clearScrollableBackgroundsInView:(NSView *)view {
    if (view == nil || [view isKindOfClass:[ZestyBackgroundEffectView class]]) {
        return;
    }

    [self zest_clearTargetApplicationBackgroundInView:view];
    [self zest_clearLargeContainerBackgroundInView:view];
    [self zest_clearSwiftUIGroupBackgroundInView:view];
    [self zest_clearSwiftUIFlatHostingBackgroundInView:view];

    if ([view isKindOfClass:[NSScrollView class]]) {
        NSScrollView *scrollView = (NSScrollView *)view;
        if ([self zest_shouldClearScrollView:scrollView]) {
            if (scrollView.drawsBackground) {
                scrollView.drawsBackground = NO;
            }
            if (scrollView.backgroundColor.alphaComponent != 0.0) {
                scrollView.backgroundColor = NSColor.clearColor;
            }
            if (scrollView.contentView.drawsBackground) {
                scrollView.contentView.drawsBackground = NO;
            }
            if (scrollView.contentView.backgroundColor.alphaComponent != 0.0) {
                scrollView.contentView.backgroundColor = NSColor.clearColor;
            }
            [self zest_clearDocumentBackgroundForScrollView:scrollView];
        }
    } else if ([view isKindOfClass:[NSClipView class]]) {
        NSClipView *clipView = (NSClipView *)view;
        NSScrollView *scrollView = clipView.enclosingScrollView;
        if (scrollView != nil && [self zest_shouldClearScrollView:scrollView]) {
            if (clipView.drawsBackground) {
                clipView.drawsBackground = NO;
            }
            if (clipView.backgroundColor.alphaComponent != 0.0) {
                clipView.backgroundColor = NSColor.clearColor;
            }
        }
    }

    if ([view isKindOfClass:[NSTableView class]]) {
        NSTableView *tableView = (NSTableView *)view;
        if (tableView.usesAlternatingRowBackgroundColors) {
            tableView.usesAlternatingRowBackgroundColors = NO;
        }
        if (tableView.backgroundColor.alphaComponent != 0.0) {
            tableView.backgroundColor = NSColor.clearColor;
        }
    } else if ([view isKindOfClass:[NSTableRowView class]]) {
        NSTableRowView *rowView = (NSTableRowView *)view;
        if (rowView.backgroundColor.alphaComponent != 0.0) {
            rowView.backgroundColor = NSColor.clearColor;
        }
    } else if ([view isKindOfClass:[NSCollectionView class]]) {
        NSCollectionView *collectionView = (NSCollectionView *)view;
        if (collectionView.backgroundColors.count != 1 ||
            collectionView.backgroundColors.firstObject.alphaComponent != 0.0) {
            collectionView.backgroundColors = @[ NSColor.clearColor ];
        }
    }

    for (NSView *subview in view.subviews.copy) {
        [self zest_clearScrollableBackgroundsInView:subview];
    }
}

- (void)zest_reconcileWindow:(NSWindow *)theWindow {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self zest_reconcileWindow:theWindow];
        });
        return;
    }

    if (![self zest_shouldProcessWindow:theWindow]) {
        ZestyBackgroundEffectView *effectView = objc_getAssociatedObject(theWindow, backgroundEffect);
        [effectView removeFromSuperview];
        objc_setAssociatedObject(theWindow, backgroundEffect, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    NSView *contentView = theWindow.contentView;
    if (contentView == nil) {
        return;
    }

    NSView *windowFrameView = contentView.superview;
    if (windowFrameView == nil) {
        return;
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.systempreferences"]) {
        theWindow.opaque = NO;
        theWindow.backgroundColor = NSColor.clearColor;
        [self zest_suppressBackgroundForLayer:contentView.layer];
    }

    if ([self zest_isSystemSettingsExtensionProcess]) {
        theWindow.opaque = NO;
        theWindow.backgroundColor = NSColor.clearColor;
        [self zest_clearSystemSettingsExtensionBackgroundsInView:contentView];
    } else {
        [self zest_clearScrollableBackgroundsInView:contentView];
    }
    ZestyBackgroundEffectView *effectView = objc_getAssociatedObject(theWindow, backgroundEffect);
    if (![self zest_shouldInstallEffectInCurrentProcess]) {
        [effectView removeFromSuperview];
        objc_setAssociatedObject(theWindow, backgroundEffect, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [CATransaction commit];
        return;
    }

    if (effectView == nil) {
        effectView = [[ZestyBackgroundEffectView alloc] initWithFrame:contentView.frame];
        effectView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        effectView.blendingMode = NSVisualEffectBlendingModeBehindWindow;
        effectView.material = NSVisualEffectMaterialHUDWindow;
        effectView.state = NSVisualEffectStateActive;
        effectView.identifier = @"zestyWin.backgroundEffect";
        objc_setAssociatedObject(theWindow, backgroundEffect, effectView, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    if (!NSEqualRects(effectView.frame, contentView.frame)) {
        effectView.frame = contentView.frame;
    }

    NSArray<NSView *> *frameSubviews = windowFrameView.subviews;
    NSUInteger contentIndex = [frameSubviews indexOfObjectIdenticalTo:contentView];
    NSUInteger effectIndex = [frameSubviews indexOfObjectIdenticalTo:effectView];
    BOOL effectNeedsRepositioning = effectView.superview != windowFrameView ||
                                    effectIndex == NSNotFound ||
                                    contentIndex == NSNotFound ||
                                    effectIndex > contentIndex;
    if (effectNeedsRepositioning) {
        [effectView removeFromSuperview];
        [windowFrameView addSubview:effectView positioned:NSWindowBelow relativeTo:contentView];
    }
    zest_applyWindowTint(effectView);

    [CATransaction commit];
}

- (void)zest_runDeferredCleanupForWindow:(NSWindow *)window remainingPasses:(NSUInteger)remainingPasses {
    if (window == nil || remainingPasses == 0) {
        if (window != nil) {
            objc_setAssociatedObject(window, deferredCleanupPending, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self zest_reconcileWindow:window];
        [self zest_runDeferredCleanupForWindow:window remainingPasses:remainingPasses - 1];
    });
}

- (void)zest_scheduleDeferredCleanupForWindow:(NSWindow *)window {
    if (objc_getAssociatedObject(window, deferredCleanupPending) != nil) {
        return;
    }

    objc_setAssociatedObject(window, deferredCleanupPending, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [self zest_runDeferredCleanupForWindow:window remainingPasses:4];
}

- (void)zest_addVisualEffectView:(NSWindow *)theWindow {
    if (![self zest_shouldProcessWindow:theWindow]) {
        [self zest_reconcileWindow:theWindow];
        return;
    }

    [self zest_reconcileWindow:theWindow];
    [self zest_scheduleDeferredCleanupForWindow:theWindow];
}

-(void)zest_initializePrefs {
    if (!sharedPrefs)
    {
        sharedPrefs = [[NSUserDefaults alloc] initWithSuiteName:@"org.w0lf.zestyWin"];
        sharedDict = [sharedPrefs dictionaryRepresentation];
    }
    // Blacklist
    NSArray *blacklist = @[ @"com.apple.finder", @"com.apple.iTunes", @"com.apple.Terminal", @"com.sublimetext.2", @"com.sublimetext.3", @"com.apple.dt.Xcode", @"com.MrKai77.Loop", @"com.apple.Siri", @"com.apple.MenuBarAgent", @"com.apple.controlcenter", @"com.apple.systemuiserver", @"com.apple.IconComposer", @"com.apple.notificationcenterui", @"com.google.Chrome.canary", @"com.google.Chrome", @"com.apple.TextEdit", @"org.w0lf.cDock"];
    for (id item in blacklist)
        if ([sharedDict objectForKey:item] == nil)
            [sharedPrefs setInteger:0 forKey:item];
    [sharedPrefs synchronize];
    sharedDict = [sharedPrefs dictionaryRepresentation];
}

@end
