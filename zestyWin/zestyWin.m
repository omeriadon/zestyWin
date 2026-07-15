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

@interface zestyWin : NSObject
@end

zestyWin                *plugin;
static NSUserDefaults   *sharedPrefs = nil;
static NSDictionary     *sharedDict = nil;
static void             *backgroundEffect = &backgroundEffect;
static void             *deferredCleanupPending = &deferredCleanupPending;
static void             *suppressesLayerBackground = &suppressesLayerBackground;
static void             *suppressesLayerOpacity = &suppressesLayerOpacity;
static IMP              originalLayerSetBackgroundColor = NULL;
static IMP              originalLayerSetOpacity = NULL;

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

    NSOperatingSystemVersion osVersion = [[NSProcessInfo processInfo] operatingSystemVersion];
    NSLog(@"macOS %ld.%ld, zestyWin loaded...", (long)osVersion.majorVersion, (long)osVersion.minorVersion);
}

- (void)zest_applicationDidFinishLaunching:(NSNotification *)notification {
    [self zest_addEffectsToExistingWindows];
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
        return NO;
    }

    NSString *path = bundleURL.path;
    return ![path containsString:@"/XPCServices/"] &&
           ![path containsString:@"/ExtensionKit/Extensions/"];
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
        return NO;
    }

    NSString *documentClassName = NSStringFromClass(documentView.class);
    if ([documentClassName containsString:@"WK"] || [documentClassName containsString:@"WebView"]) {
        return NO;
    }

    return YES;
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

    [self zest_clearScrollableBackgroundsInView:contentView];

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
    NSArray *blacklist = @[ @"com.apple.finder", @"com.apple.iTunes", @"com.apple.Terminal", @"com.sublimetext.2", @"com.sublimetext.3", @"com.apple.notificationcenterui", @"com.google.Chrome.canary", @"com.google.Chrome", @"com.apple.TextEdit", @"org.w0lf.cDock"];
    for (id item in blacklist)
        if ([sharedDict objectForKey:item] == nil)
            [sharedPrefs setInteger:0 forKey:item];
    [sharedPrefs synchronize];
    sharedDict = [sharedPrefs dictionaryRepresentation];
}

@end
