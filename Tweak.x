#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <os/log.h>

@interface SBAlertItem : NSObject
- (void)dismiss;
- (void)dismiss:(NSInteger)reason;
- (UIAlertController *)alertController;
@end

@interface SBUserNotificationAlert : SBAlertItem
@property (nonatomic, retain) NSString *alertHeader;
@property (nonatomic, retain) id alertMessage;
- (void)_sendResponse:(int)response;
- (void)cancel;
- (void)_cleanup;
@end

@interface SBAlertItemsController : NSObject
+ (instancetype)sharedInstance;
- (void)activateAlertItem:(SBAlertItem *)alertItem;
- (void)activateAlertItem:(SBAlertItem *)alertItem animated:(BOOL)animated;
- (void)deactivateAlertItem:(SBAlertItem *)alertItem;
- (void)deactivateAlertItem:(SBAlertItem *)alertItem reason:(int)reason;
- (void)deactivateAlertItem:(SBAlertItem *)alertItem reason:(int)reason animated:(BOOL)animated;
@end

@interface UIAlertController (AutoDismissTouchIDPrivate)
@property (readonly) NSMutableArray *_actions;
@property (readonly) UIView *_dimmingView;
@property (nonatomic, readonly) SBAlertItem *alertItem;
- (void)_dismissWithAction:(id)action dismissCompletion:(void (^)(void))completion;
- (void)_dismissWithCancelAction;
@end

static const void *kADTouchIDUIHandledKey = &kADTouchIDUIHandledKey;
static const void *kADTouchIDItemScheduledKey = &kADTouchIDItemScheduledKey;
static const void *kADTouchIDItemDeactivatedKey = &kADTouchIDItemDeactivatedKey;

static os_log_t ADTouchIDLog(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        log = os_log_create("com.local.autodismisstouchid", "tweak");
    });
    return log;
}

static NSString *ADTouchIDStringValue(id value) {
    if ([value isKindOfClass:[NSString class]]) {
        return (NSString *)value;
    }
    if ([value isKindOfClass:[NSAttributedString class]]) {
        return [(NSAttributedString *)value string];
    }
    return nil;
}

static BOOL ADTouchIDIsActivationErrorAlert(NSString *title, id messageObj) {
    NSString *message = ADTouchIDStringValue(messageObj);
    if (message.length == 0) {
        return NO;
    }

    NSArray<NSString *> *patterns = @[
        @"Unable to activate Touch ID",
        @"Không thể kích hoạt Touch ID"
    ];

    for (NSString *pattern in patterns) {
        if ([message rangeOfString:pattern options:NSCaseInsensitiveSearch].location != NSNotFound) {
            return YES;
        }
    }

    return NO;
}

static BOOL ADTouchIDIsTargetAlertController(UIAlertController *alert) {
    if (!alert || alert.preferredStyle != UIAlertControllerStyleAlert) {
        return NO;
    }
    return ADTouchIDIsActivationErrorAlert(alert.title, alert.message);
}

static BOOL ADTouchIDIsTargetAlertItem(id alertItem) {
    if (!alertItem) {
        return NO;
    }

    NSString *header = nil;
    id message = nil;

    if ([alertItem respondsToSelector:@selector(alertHeader)]) {
        header = [(SBUserNotificationAlert *)alertItem alertHeader];
    }
    if ([alertItem respondsToSelector:@selector(alertMessage)]) {
        message = [(SBUserNotificationAlert *)alertItem alertMessage];
    }
    if (ADTouchIDIsActivationErrorAlert(header, message)) {
        return YES;
    }

    if ([alertItem respondsToSelector:@selector(alertController)]) {
        UIAlertController *controller = [(SBAlertItem *)alertItem alertController];
        if ([controller isKindOfClass:[UIAlertController class]] && ADTouchIDIsTargetAlertController(controller)) {
            return YES;
        }
    }

    return NO;
}

static void ADTouchIDHideAlertChrome(UIAlertController *alert) {
    alert.view.hidden = YES;
    if ([alert respondsToSelector:@selector(_dimmingView)]) {
        alert._dimmingView.hidden = YES;
    }
}

static UIAlertAction *ADTouchIDFindOKAction(UIAlertController *alert) {
    NSArray *candidates = alert.actions;
    if (candidates.count == 0 && [alert respondsToSelector:@selector(_actions)]) {
        candidates = alert._actions;
    }

    for (id obj in candidates) {
        if ([obj isKindOfClass:[UIAlertAction class]]) {
            UIAlertAction *action = (UIAlertAction *)obj;
            if ([action.title caseInsensitiveCompare:@"OK"] == NSOrderedSame) {
                return action;
            }
        }
    }

    id first = candidates.firstObject;
    return [first isKindOfClass:[UIAlertAction class]] ? (UIAlertAction *)first : nil;
}

static void ADTouchIDMarkAlertItemHandled(UIAlertController *alert) {
    if ([alert respondsToSelector:@selector(alertItem)]) {
        id item = [alert valueForKey:@"alertItem"];
        if (item) {
            objc_setAssociatedObject(item, kADTouchIDItemDeactivatedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

static void ADTouchIDDismissAlertController(UIAlertController *alert) {
    ADTouchIDHideAlertChrome(alert);
    ADTouchIDMarkAlertItemHandled(alert);

    UIAlertAction *targetAction = ADTouchIDFindOKAction(alert);
    if (targetAction && [alert respondsToSelector:@selector(_dismissWithAction:dismissCompletion:)]) {
        os_log(ADTouchIDLog(), "Dismissing Touch ID alert via _dismissWithAction:");
        [alert _dismissWithAction:targetAction dismissCompletion:nil];
        return;
    }

    Class sbAlertCtrlClass = %c(_SBAlertController);
    if (sbAlertCtrlClass && [alert isKindOfClass:sbAlertCtrlClass] && [alert respondsToSelector:@selector(alertItem)]) {
        id item = [alert valueForKey:@"alertItem"];
        if ([item respondsToSelector:@selector(dismiss)]) {
            os_log(ADTouchIDLog(), "Dismissing _SBAlertController alertItem");
            [(SBAlertItem *)item dismiss];
            return;
        }
    }

    if ([alert respondsToSelector:@selector(_dismissWithCancelAction)]) {
        os_log(ADTouchIDLog(), "Dismissing Touch ID alert via _dismissWithCancelAction");
        [alert _dismissWithCancelAction];
        return;
    }

    os_log(ADTouchIDLog(), "Dismissing Touch ID alert via dismissViewControllerAnimated:");
    [alert dismissViewControllerAnimated:NO completion:nil];
}

static void ADTouchIDScheduleAlertItemFallback(SBAlertItemsController *controller, SBAlertItem *alertItem) {
    if ([objc_getAssociatedObject(alertItem, kADTouchIDItemScheduledKey) boolValue]) {
        return;
    }
    objc_setAssociatedObject(alertItem, kADTouchIDItemScheduledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    __weak SBAlertItemsController *weakController = controller;
    __weak SBAlertItem *weakItem = alertItem;

    // Fallback in case iOS 16+ presents an SBAlertItem without triggering UIAlertController's viewDidAppear:.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SBAlertItem *strongItem = weakItem;
        if (!strongItem || [objc_getAssociatedObject(strongItem, kADTouchIDItemDeactivatedKey) boolValue]) {
            return;
        }

        os_log(ADTouchIDLog(), "Running fallback dismissal for SBAlertItem %{public}@", NSStringFromClass([strongItem class]));

        if ([strongItem respondsToSelector:@selector(_sendResponse:)]) {
            [(SBUserNotificationAlert *)strongItem _sendResponse:0];
        }

        SBAlertItemsController *strongController = weakController;
        if (strongController && [strongController respondsToSelector:@selector(deactivateAlertItem:reason:animated:)]) {
            [strongController deactivateAlertItem:strongItem reason:1 animated:NO];
        } else if (strongController && [strongController respondsToSelector:@selector(deactivateAlertItem:)]) {
            [strongController deactivateAlertItem:strongItem];
        } else if ([strongItem respondsToSelector:@selector(dismiss)]) {
            [strongItem dismiss];
        }
    });
}

%group UIKitHooks

%hook UIViewController

- (void)presentViewController:(UIViewController *)viewControllerToPresent animated:(BOOL)flag completion:(void (^)(void))completion {
    if ([viewControllerToPresent isKindOfClass:[UIAlertController class]] &&
        ADTouchIDIsTargetAlertController((UIAlertController *)viewControllerToPresent)) {
        ADTouchIDHideAlertChrome((UIAlertController *)viewControllerToPresent);
        %orig(viewControllerToPresent, NO, completion);
        return;
    }
    %orig;
}

%end

%hook UIAlertController

- (void)viewDidLoad {
    %orig;
    if (ADTouchIDIsTargetAlertController(self)) {
        ADTouchIDHideAlertChrome(self);
    }
}

- (void)viewWillAppear:(BOOL)animated {
    %orig;
    if (ADTouchIDIsTargetAlertController(self)) {
        ADTouchIDHideAlertChrome(self);
    }
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    if (!ADTouchIDIsTargetAlertController(self)) {
        return;
    }

    ADTouchIDHideAlertChrome(self);

    if ([objc_getAssociatedObject(self, kADTouchIDUIHandledKey) boolValue]) {
        return;
    }
    objc_setAssociatedObject(self, kADTouchIDUIHandledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    __weak UIAlertController *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIAlertController *strongSelf = weakSelf;
        if (strongSelf) {
            ADTouchIDDismissAlertController(strongSelf);
        }
    });
}

%end

%end

%group SpringBoardHooks

%hook SBAlertItemsController

- (void)activateAlertItem:(SBAlertItem *)alertItem animated:(BOOL)animated {
    if (ADTouchIDIsTargetAlertItem(alertItem)) {
        %orig(alertItem, NO);
        ADTouchIDScheduleAlertItemFallback(self, alertItem);
        return;
    }
    %orig;
}

- (void)activateAlertItem:(SBAlertItem *)alertItem {
    if (ADTouchIDIsTargetAlertItem(alertItem)) {
        %orig;
        ADTouchIDScheduleAlertItemFallback(self, alertItem);
        return;
    }
    %orig;
}

- (void)deactivateAlertItem:(SBAlertItem *)alertItem reason:(int)reason animated:(BOOL)animated {
    if (alertItem) {
        objc_setAssociatedObject(alertItem, kADTouchIDItemDeactivatedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    %orig;
}

- (void)deactivateAlertItem:(SBAlertItem *)alertItem reason:(int)reason {
    if (alertItem) {
        objc_setAssociatedObject(alertItem, kADTouchIDItemDeactivatedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    %orig;
}

- (void)deactivateAlertItem:(SBAlertItem *)alertItem {
    if (alertItem) {
        objc_setAssociatedObject(alertItem, kADTouchIDItemDeactivatedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    %orig;
}

%end

%hook SBUserNotificationAlert

- (void)_cleanup {
    objc_setAssociatedObject(self, kADTouchIDItemDeactivatedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    %orig;
}

%end

%end

%ctor {
    %init(UIKitHooks);

    NSString *bundleID = [NSBundle mainBundle].bundleIdentifier;
    if ([bundleID isEqualToString:@"com.apple.springboard"]) {
        %init(SpringBoardHooks);
    }

    os_log(ADTouchIDLog(), "AutoDismissTouchID loaded in %{public}@", bundleID ?: @"(unknown)");
}
