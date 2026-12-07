// Hide the engagement buttons (Gift a Sub / Subscribe) that sit over the video
// next to the chat column.
//
// Twitch <= 31.1: SwiftUI hosting view whose runtime class name contains
//   OverlayColumnChatEngagementButtonView
// Twitch 31.3+:  React Native (Fabric). Every button is a generic
//   RCTViewComponentView, so the class name is useless. React's testID ends up
//   in accessibilityIdentifier instead, and the buttons observed so far use
//   "column-chat-overlay-<name>" (e.g. "column-chat-overlay-gift"). Hiding that
//   one view hides both the capsule and the label, since they are its children.
//
// Both matchers stay active, so older Twitch versions keep working.

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <string.h>
#import "SettingsKeys.h"

extern NSUserDefaults *tweakDefaults;

@interface RCTViewComponentView : UIView
@end

// Treat a missing key as enabled so this remains default-on without depending
// on constructor order between Logos source files.
BOOL twab_hideOverlayEngagementButtonsEnabled(void) {
    id configured = [tweakDefaults objectForKey:TWABKeyHideOverlayEngagementButtons];
    return configured ? [configured boolValue] : YES;
}

static NSString *const kTWABRNIdentifierPrefix = @"column-chat-overlay-";

// Marks views that WE hid, so a React view that is later recycled for some
// other component can be shown again.
static const void *kTWABHiddenByUsKey = &kTWABHiddenByUsKey;

// Lets us un-hide a view without our own setHidden: hook forcing it back.
static BOOL twab_allowUnhide = NO;

static Class twab_RCTViewComponentViewClass(void) {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cls = objc_getClass("RCTViewComponentView"); });
    return cls;
}

static BOOL twab_isOverlayEngagementView(UIView *view) {
    if (!view) return NO;

    // React Native (31.3+): match on the testID.
    Class rcv = twab_RCTViewComponentViewClass();
    if (rcv && [view isMemberOfClass:rcv]) {
        NSString *ident = view.accessibilityIdentifier;
        return ident.length > 0 && [ident hasPrefix:kTWABRNIdentifierPrefix];
    }

    // SwiftUI (<= 31.1): match on the runtime class name. Swift class names
    // start with "_Tt", so skip the strstr for everything else.
    const char *name = class_getName(object_getClass(view));
    return name && name[0] == '_' && name[1] == 'T' &&
           strstr(name, "OverlayColumnChatEngagementButtonView") != NULL;
}

static void twab_hideOverlayEngagementViewIfNeeded(UIView *view) {
    if (twab_isOverlayEngagementView(view) &&
        twab_hideOverlayEngagementButtonsEnabled() && !view.hidden) {
        objc_setAssociatedObject(view, kTWABHiddenByUsKey, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [view setHidden:YES];
    }
}

static void twab_scanOverlayEngagementViews(UIView *root) {
    if (!root) return;
    twab_hideOverlayEngagementViewIfNeeded(root);
    for (UIView *subview in [root.subviews copy]) {
        twab_scanOverlayEngagementViews(subview);
    }
}

static void twab_scanAllWindowsForOverlayEngagementViews(void) {
    if (!twab_hideOverlayEngagementButtonsEnabled()) return;
    for (UIWindow *window in [UIApplication.sharedApplication.windows copy]) {
        twab_scanOverlayEngagementViews(window);
    }
}

// The player UI can be populated after its view controller has appeared.
// Sweep immediately and after two short delays so a newly opened/reused player
// is covered even if its views were inserted without a lifecycle callback.
static void twab_scheduleOverlayEngagementScans(void) {
    if (!twab_hideOverlayEngagementButtonsEnabled()) return;
    for (NSNumber *delayMs in @[ @0, @250, @1000 ]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     delayMs.unsignedLongLongValue * NSEC_PER_MSEC),
                       dispatch_get_main_queue(), ^{
            twab_scanAllWindowsForOverlayEngagementViews();
        });
    }
}

// Called by the settings switch so enabling the option also affects an
// already-visible player. Disabling deliberately does not force views visible;
// Twitch regains control of their visibility as it recreates the overlay.
void twab_hideCurrentOverlayEngagementViews(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        twab_scanAllWindowsForOverlayEngagementViews();
    });
}

// ---------------------------------------------------------------------------
// DEBUG: logs the ancestor chain of every React Native view whose testID
// starts with "column-chat", once per distinct id/label. Use it to find the
// Subscribe button's id. Set to 0 (or delete this block and the call in
// didMoveToWindow) when done.
//
// NSLog redacts %@ as <private>, so this appends to
// <Twitch app container>/Documents/twab_debug.log instead.
// ---------------------------------------------------------------------------
#define TWAB_DEBUG_DUMP 0

#if TWAB_DEBUG_DUMP
static void twab_debugLog(NSString *message) {
    static dispatch_queue_t queue;
    static NSString *path;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("twab.debuglog", DISPATCH_QUEUE_SERIAL);
        NSString *docs = NSSearchPathForDirectoriesInDomains(
            NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        path = [docs stringByAppendingPathComponent:@"twab_debug.log"];
    });

    NSString *line = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], message];
    dispatch_async(queue, ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:path]) {
            [fm createFileAtPath:path contents:nil attributes:nil];
        }
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
        if (!fh) return;
        [fh seekToEndOfFile];
        [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [fh closeFile];
    });
}

static void twab_debugDumpIfCandidate(UIView *view) {
    if (!view || !view.window) return;
    Class rcv = twab_RCTViewComponentViewClass();
    if (!rcv || ![view isMemberOfClass:rcv]) return;

    __weak UIView *weakView = view;
    // React Native sets ids/frames after the view joins the window, so wait a
    // moment before reading them.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIView *v0 = weakView;
        if (!v0 || !v0.window) return;
        if (![v0.accessibilityIdentifier hasPrefix:@"column-chat"]) return;

        // Only log each distinct id/label once per launch.
        static NSMutableSet<NSString *> *seen;
        if (!seen) seen = [NSMutableSet set];
        NSString *key = [NSString stringWithFormat:@"%@|%@",
                         v0.accessibilityIdentifier, v0.accessibilityLabel];
        if ([seen containsObject:key]) return;
        [seen addObject:key];

        NSMutableString *chain = [NSMutableString string];
        int depth = 0;
        for (UIView *v = v0; v && depth < 5; v = v.superview, depth++) {
            [chain appendFormat:@"\n  [%d] %s id=%@ label=%@ frame=%@ alpha=%.2f hidden=%d subviews=%lu",
                depth,
                class_getName(object_getClass(v)),
                v.accessibilityIdentifier,
                v.accessibilityLabel,
                NSStringFromCGRect(v.frame),
                v.alpha,
                v.hidden,
                (unsigned long)v.subviews.count];
        }
        for (UIView *child in v0.subviews) {
            [chain appendFormat:@"\n  child: %s id=%@ label=%@ frame=%@",
                class_getName(object_getClass(child)),
                child.accessibilityIdentifier,
                child.accessibilityLabel,
                NSStringFromCGRect(child.frame)];
        }
        twab_debugLog([NSString stringWithFormat:@"[twab] candidate:%@", chain]);
    });
}
#endif

%hook UIView

- (void)didMoveToWindow {
    %orig;
    twab_hideOverlayEngagementViewIfNeeded(self);
#if TWAB_DEBUG_DUMP
    twab_debugDumpIfCandidate(self);
#endif
}

// The parent still receives didAddSubview: when a new player/overlay subtree is
// inserted, so hide any matching view in the inserted subtree here.
- (void)didAddSubview:(UIView *)subview {
    %orig(subview);
    if (twab_hideOverlayEngagementButtonsEnabled()) {
        twab_scanOverlayEngagementViews(subview);
    }
}

- (void)setHidden:(BOOL)hidden {
    if (!twab_allowUnhide && !hidden &&
        twab_isOverlayEngagementView(self) &&
        twab_hideOverlayEngagementButtonsEnabled()) {
        hidden = YES;
    }
    %orig(hidden);
}

%end


%hook UIViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig(animated);
    twab_scheduleOverlayEngagementScans();
}

%end


// React Native reuses native views for different components. If we hid one and
// React recycles it, make it visible again so some unrelated element doesn't
// stay invisible. If it is reused for an engagement button, the mount path
// above hides it again.
%hook RCTViewComponentView

- (void)prepareForRecycle {
    %orig;
    if (objc_getAssociatedObject(self, kTWABHiddenByUsKey)) {
        objc_setAssociatedObject(self, kTWABHiddenByUsKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        twab_allowUnhide = YES;
        [self setHidden:NO];
        twab_allowUnhide = NO;
    }
}

%end
