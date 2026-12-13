#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <CoreFoundation/CoreFoundation.h>
#import <UIKit/UIKit.h>

@interface DI15RootListController : PSListController
@end

static NSString *const kDI15PrefsDomain = @"com.jdev.dynamicisland15";

static double DI15ReadNumber(NSString *key, double fallback) {
    CFStringRef v = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                              (__bridge CFStringRef)kDI15PrefsDomain);
    double result = fallback;
    if (v) {
        if (CFGetTypeID(v) == CFNumberGetTypeID()) {
            double d = 0;
            if (CFNumberGetValue((CFNumberRef)v, kCFNumberDoubleType, &d)) result = d;
        }
        CFRelease(v);
    }
    return result;
}

static void DI15WriteNumber(NSString *key, double value) {
    NSNumber *number = @(value);
    CFPreferencesSetAppValue((__bridge CFStringRef)key,
                             (__bridge CFNumberRef)number,
                             (__bridge CFStringRef)kDI15PrefsDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)kDI15PrefsDomain);
}

static void DI15WriteBool(NSString *key, BOOL value) {
    CFPreferencesSetAppValue((__bridge CFStringRef)key,
                             value ? kCFBooleanTrue : kCFBooleanFalse,
                             (__bridge CFStringRef)kDI15PrefsDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)kDI15PrefsDomain);
}

@implementation DI15RootListController

#pragma mark - 构造

- (PSSpecifier *)groupSpecifier:(NSString *)name footer:(NSString *)footer {
    PSSpecifier *group = [PSSpecifier groupSpecifierWithName:name];
    if (footer.length > 0) {
        [group setProperty:footer forKey:@"footerText"];
    }
    return group;
}

- (PSSpecifier *)switchSpecifier:(NSString *)title key:(NSString *)key def:(BOOL)def {
    PSSpecifier *spec = [PSSpecifier preferenceSpecifierNamed:title
                                                       target:self
                                                          set:@selector(setPreferenceValue:specifier:)
                                                          get:@selector(readPreferenceValue:)
                                                       detail:nil
                                                         cell:PSSwitchCell
                                                         edit:nil];
    [spec setProperty:key forKey:@"key"];
    [spec setProperty:kDI15PrefsDomain forKey:@"defaults"];
    [spec setProperty:@(def) forKey:@"default"];
    return spec;
}

// 一行一个参数，label 里直接带上当前值，点一下弹窗输入
- (PSSpecifier *)numberSpecifier:(NSString *)title key:(NSString *)key def:(double)def {
    double current = DI15ReadNumber(key, def);
    NSString *label = [NSString stringWithFormat:@"%@　%.1f", title, current];

    PSSpecifier *spec = [PSSpecifier preferenceSpecifierNamed:label
                                                       target:self
                                                          set:NULL
                                                          get:NULL
                                                       detail:nil
                                                         cell:PSButtonCell
                                                         edit:nil];
    spec.buttonAction = @selector(editNumber:);
    [spec setProperty:key forKey:@"numberKey"];
    return spec;
}

- (NSArray *)specifiers {
    if (_specifiers) return _specifiers;

    NSMutableArray *specs = [NSMutableArray array];

    [specs addObject:[self groupSpecifier:@"" footer:@"关掉后岛立即消失，无需重启桌面。"]];
    [specs addObject:[self switchSpecifier:@"启用灵动岛" key:@"enabled" def:YES]];

    [specs addObject:[self groupSpecifier:@"尺寸"
                                   footer:@"点任意一行输入数值，保存后约 1 秒生效。\n宽度：刚好包住刘海，比刘海窄会整条被遮住。\n高度：底部露出量，36.5 时约露出 3pt。"]];
    [specs addObject:[self numberSpecifier:@"宽度（pt）" key:@"islandWidth" def:160.0]];
    [specs addObject:[self numberSpecifier:@"高度（pt）" key:@"islandHeight" def:36.5]];
    [specs addObject:[self numberSpecifier:@"顶部偏移（pt）" key:@"islandTop" def:-3.0]];
    [specs addObject:[self numberSpecifier:@"展开卡片位置" key:@"islandExpandedTop" def:20.0]];

    [specs addObject:[self groupSpecifier:@"通知"
                                   footer:@"开启后横幅通知不再从顶部弹出，改为在岛上显示标题、内容和 App 图标；关闭则恢复系统原生横幅。"]];
    [specs addObject:[self switchSpecifier:@"通知走灵动岛" key:@"notifyEnabled" def:YES]];
    [specs addObject:[self numberSpecifier:@"停留时长（秒）" key:@"notificationDuration" def:5.0]];

    [specs addObject:[self groupSpecifier:@"外观"
                                   footer:@"关：整条横幅纯黑，和刘海连成一体，最贴近真机效果。\n开：展开卡片用毛玻璃，收起时半透明能看到壁纸。"]];
    [specs addObject:[self switchSpecifier:@"毛玻璃背景" key:@"useBlurBackground" def:NO]];

    [specs addObject:[self groupSpecifier:@"横屏"
                                   footer:@"横屏时灵动岛会自动移到刘海那一侧并垂直居中。\n开启「横屏不生效」后，横屏时整个岛直接隐藏，回到竖屏再出现。"]];
    [specs addObject:[self switchSpecifier:@"横屏不生效" key:@"hideInLandscape" def:YES]];

    [specs addObject:[self groupSpecifier:@"录屏 / 截图"
                                   footer:@"录屏时自动隐藏：系统录屏开始/结束自动隐藏/恢复。\n截图时自动隐藏：按下截图键的瞬间先收起岛，拍完自动恢复。"]];
    [specs addObject:[self switchSpecifier:@"录屏时隐藏岛" key:@"hideWhenCaptured" def:YES]];
    [specs addObject:[self switchSpecifier:@"截图时隐藏岛" key:@"hideWhenScreenshot" def:YES]];

    [specs addObject:[self groupSpecifier:@"工具" footer:@""]];
    PSSpecifier *reset = [PSSpecifier preferenceSpecifierNamed:@"恢复默认尺寸"
                                                        target:self
                                                           set:NULL
                                                           get:NULL
                                                        detail:nil
                                                          cell:PSButtonCell
                                                          edit:nil];
    reset.buttonAction = @selector(resetDefaults);
    [specs addObject:reset];

    [specs addObject:[self groupSpecifier:@"调试"
                                   footer:@"日志：defaults read com.jdev.dynamicisland15.diag log | tail -40\n\n长按屏幕顶部的胶囊可进入校准模式（点 +3 宽、双击 +2 高、长按保存）。"]];

    _specifiers = specs;
    return _specifiers;
}

#pragma mark - 输入

- (void)editNumber:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"numberKey"];
    if (key.length == 0) return;

    double current = DI15ReadNumber(key, 0);
    NSString *title = [specifier name];

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:@"输入新数值"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __weak DI15RootListController *weakSelf = self;
    __weak UIAlertController *weakAlert = alert;

    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
        textField.textAlignment = NSTextAlignmentCenter;
        textField.text = [NSString stringWithFormat:@"%.1f", current];
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];

    [alert addAction:[UIAlertAction actionWithTitle:@"取消"
                                             style:UIAlertActionStyleCancel
                                           handler:nil]];

    [alert addAction:[UIAlertAction actionWithTitle:@"保存"
                                             style:UIAlertActionStyleDefault
                                           handler:^(UIAlertAction *action) {
        NSString *text = weakAlert.textFields.firstObject.text;
        if (text.length == 0) return;
        double value = [text doubleValue];
        DI15WriteNumber(key, value);
        [weakSelf reloadSpecifiers];
    }]];

    [self presentViewController:alert animated:YES completion:nil];
}

- (void)resetDefaults {
    DI15WriteNumber(@"islandWidth", 160.0);
    DI15WriteNumber(@"islandHeight", 36.5);
    DI15WriteNumber(@"islandTop", -3.0);
    DI15WriteNumber(@"islandExpandedTop", 20.0);
    DI15WriteNumber(@"notificationDuration", 5.0);
    DI15WriteBool(@"enabled", YES);
    DI15WriteBool(@"notifyEnabled", YES);
    DI15WriteBool(@"hideWhenCaptured", YES);
    DI15WriteBool(@"hideWhenScreenshot", YES);
    DI15WriteBool(@"hideInLandscape", YES);
    DI15WriteBool(@"useBlurBackground", NO);
    [self reloadSpecifiers];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    [super setPreferenceValue:value specifier:specifier];
    CFPreferencesAppSynchronize((__bridge CFStringRef)kDI15PrefsDomain);
}

@end
