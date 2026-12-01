//
//  Notification.m
//  LiveContainer
//
//  Created by s s on 2025/7/21.
//

#import "UserNotifications/UserNotifications.h"
#import "../LiveContainer/utils.h"
#import "LCSharedUtils.h"
@interface UNUserNotificationCenter(private)
@property (nonatomic, copy) NSString *bundleIdentifier;
@end

__attribute__((constructor))
static void UNHooksInit(void) {
    if(!NSUserDefaults.lcGuestAppId) return;
    // Global "forward guest app notifications" switch in Settings
    // (on by default). When the user turns it off, guest notifications
    // are left alone entirely.
    // NOTE: use NSClassFromString, never [LCSharedUtils ...] directly.
    // LCSharedUtils lives in LiveContainerShared.framework, which
    // TweakLoader.dylib does not link; a direct reference fails the
    // link with "Undefined symbols _OBJC_CLASS_$_LCSharedUtils"
    // (this is why the v2 build failed). At runtime the class is
    // present in the guest process, so the string lookup works.
    NSUserDefaults *sharedDefaults = [[NSUserDefaults alloc] initWithSuiteName:[NSClassFromString(@"LCSharedUtils") appGroupID]];
    if ([sharedDefaults objectForKey:@"LCForwardGuestNotifications"] != nil &&
        ![sharedDefaults boolForKey:@"LCForwardGuestNotifications"]) return;
    if([NSUserDefaults.guestAppInfo[@"fixLocalNotification"] boolValue] || NSUserDefaults.isSideStore) {
        [UNUserNotificationCenter.currentNotificationCenter setBundleIdentifier:[NSUserDefaults.lcMainBundle bundleIdentifier]];
    }
}
