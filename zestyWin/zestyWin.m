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
    if (bundleIdentifier.length > 0 && [sharedDict objectForKey:bundleIdentifier] != nil) {
        return;
    }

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
    if (layer == nil || layer.backgroundColor == nil || layer.contents != nil) {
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
        layer.backgroundColor = nil;
    }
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
            sublayer.backgroundColor = nil;
        } else if ([layerClassName containsString:@"ChameleonLayer"] && sublayer.opacity != 0.0) {
            sublayer.opacity = 0.0;
        }
    }
}

- (void)zest_clearScrollableBackgroundsInView:(NSView *)view {
    if (view == nil || [view isKindOfClass:[ZestyBackgroundEffectView class]]) {
        return;
    }

    [self zest_clearLargeContainerBackgroundInView:view];
    [self zest_clearSwiftUIGroupBackgroundInView:view];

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
        if (tableView.backgroundColor.alphaComponent != 0.0) {
            tableView.backgroundColor = NSColor.clearColor;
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

- (void)zest_addVisualEffectView:(NSWindow*)theWindow {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self zest_addVisualEffectView:theWindow];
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

-(void)zest_initializePrefs {
    if (!sharedPrefs)
    {
        sharedPrefs = [[NSUserDefaults alloc] initWithSuiteName:@"org.w0lf.zestyWin"];
        sharedDict = [sharedPrefs dictionaryRepresentation];
    }
    // Blacklist
    NSArray *blacklist = @[ @"com.apple.finder", @"com.apple.iTunes", @"com.apple.Terminal", @"com.sublimetext.2", @"com.sublimetext.3", @"com.apple.dt.Xcode", @"com.apple.notificationcenterui", @"com.google.Chrome.canary", @"com.google.Chrome", @"com.apple.TextEdit", @"org.w0lf.cDock"];
    for (id item in blacklist)
        if ([sharedDict objectForKey:item] == nil)
            [sharedPrefs setInteger:0 forKey:item];
    [sharedPrefs synchronize];
}

@end
