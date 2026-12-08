#import <Preferences/PSListController.h>
#import <CoreFoundation/CoreFoundation.h>

@interface DI15RootListController : PSListController
@end

@implementation DI15RootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

// 每次改值立即落盘，SpringBoard 侧每秒轮询一次即可读到新值
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    [super setPreferenceValue:value specifier:specifier];
    CFPreferencesAppSynchronize(CFSTR("com.jdev.dynamicisland15"));
}

@end
