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
    NSUserDefaults *sharedDefaults = [[NSUserDefaults alloc] initWithSuiteName:[LCSharedUtils appGroupID]];
    if ([sharedDefaults objectForKey:@"LCForwardGuestNotifications"] != nil &&
        ![sharedDefaults boolForKey:@"LCForwardGuestNotifications"]) return;
    if([NSUserDefaults.guestAppInfo[@"fixLocalNotification"] boolValue] || NSUserDefaults.isSideStore) {
        [UNUserNotificationCenter.currentNotificationCenter setBundleIdentifier:[NSUserDefaults.lcMainBundle bundleIdentifier]];
    }
}
