//
//  zestyWin.m
//  zestyWin
//
//  Created by Wolfgang Baird on 9/14/15.
//  Copyright © 2015 - 2016 Wolfgang Baird. All rights reserved.
//

@import AppKit;
#import <objc/runtime.h>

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
static void             *isActive = &isActive;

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

- (void)zest_addVisualEffectView:(NSWindow*)theWindow {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self zest_addVisualEffectView:theWindow];
        });
        return;
    }

    NSView *contentView = theWindow.contentView;
    if (contentView == nil || objc_getAssociatedObject(contentView, isActive) != nil) {
        return;
    }

    NSView *windowFrameView = contentView.superview;
    if (windowFrameView == nil) {
        return;
    }

    ZestyBackgroundEffectView *effectView = [[ZestyBackgroundEffectView alloc] initWithFrame:contentView.frame];
    effectView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    effectView.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    effectView.material = NSVisualEffectMaterialHUDWindow;
    effectView.state = NSVisualEffectStateActive;
    effectView.identifier = @"zestyWin.backgroundEffect";

    [windowFrameView addSubview:effectView positioned:NSWindowBelow relativeTo:contentView];

    objc_setAssociatedObject(contentView, isActive, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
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
