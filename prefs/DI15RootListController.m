#import <Preferences/PSListController.h>
#import <CoreFoundation/CoreFoundation.h>

@interface DI15RootListController : PSListController
@end

static NSString *const kDI15PrefsDomain = @"com.jdev.dynamicisland15";

static void DI15PrefWriteNumber(NSString *key, double value) {
    NSNumber *number = @(value);
    CFPreferencesSetAppValue((__bridge CFStringRef)key,
                             (__bridge CFNumberRef)number,
                             (__bridge CFStringRef)kDI15PrefsDomain);
}

static void DI15PrefWriteBool(NSString *key, BOOL value) {
    CFPreferencesSetAppValue((__bridge CFStringRef)key,
                             value ? kCFBooleanTrue : kCFBooleanFalse,
                             (__bridge CFStringRef)kDI15PrefsDomain);
}

@implementation DI15RootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    [super setPreferenceValue:value specifier:specifier];
    CFPreferencesAppSynchronize((__bridge CFStringRef)kDI15PrefsDomain);
}

- (void)resetDefaults {
    DI15PrefWriteNumber(@"islandWidth", 160.0);
    DI15PrefWriteNumber(@"islandHeight", 36.5);
    DI15PrefWriteNumber(@"islandTop", -3.0);
    DI15PrefWriteNumber(@"islandExpandedTop", 20.0);
    DI15PrefWriteNumber(@"notificationDuration", 5.0);
    DI15PrefWriteBool(@"enabled", YES);
    DI15PrefWriteBool(@"notifyEnabled", YES);
    DI15PrefWriteBool(@"hideWhenCaptured", YES);
    CFPreferencesAppSynchronize((__bridge CFStringRef)kDI15PrefsDomain);
    [self reloadSpecifiers];
}

@end
