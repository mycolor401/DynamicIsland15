// ============================================================
// DynamicIsland15 0.6.5
// 目标进程 : SpringBoard (com.apple.springboard)
// hook     : 仅一处 —— NCNotificationShortLookViewController 的
//            viewWillAppear: / viewWillDisappear:（通知横幅接管）
//            挂载前校验类存在 + 方法签名，签名不符直接跳过并写日志
// 进入时机 : constructor 只登记；dispatch_after(3s, main) 建窗口；
//            20s 兜底；通知 hook 在 25s 后单独 %init
// 尺寸     : 运行时参数，可从命令行改，也可长按胶囊进校准模式
//            defaults write com.jdev.dynamicisland15 islandWidth -float 200
//            defaults write com.jdev.dynamicisland15 islandHeight -float 38
//            defaults write com.jdev.dynamicisland15 islandTop -float -3
// 日志     : defaults read com.jdev.dynamicisland15.diag log
// ============================================================
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <substrate.h>
#import <dlfcn.h>
#import <stdarg.h>

static NSString *const kDI15PrefsDomain = @"com.jdev.dynamicisland15";
static NSString *const kDI15DiagDomain  = @"com.jdev.dynamicisland15.diag";
static const NSInteger kDI15MaxLogLines = 120;

#pragma mark - 日志

static NSMutableArray<NSString *> *gDI15LogLines = nil;

static NSMutableArray<NSString *> *DI15LogStore(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gDI15LogLines = [NSMutableArray array];
    });
    return gDI15LogLines;
}

static void DI15Log(NSString *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);

    NSLog(@"[DI15] %@", msg);

    NSMutableArray<NSString *> *store = DI15LogStore();
    @synchronized (store) {
        [store addObject:[NSString stringWithFormat:@"%.1f %@", CFAbsoluteTimeGetCurrent(), msg]];
        while (store.count > (NSUInteger)kDI15MaxLogLines) {
            [store removeObjectAtIndex:0];
        }
        NSString *all = [store componentsJoinedByString:@"\n"];
        CFStringRef domain = (__bridge CFStringRef)kDI15DiagDomain;
        CFPreferencesSetAppValue(CFSTR("log"), (__bridge CFStringRef)all, domain);
        CFPreferencesSetAppValue(CFSTR("last"), (__bridge CFStringRef)msg, domain);
        CFPreferencesAppSynchronize(domain);
    }
}

#pragma mark - 偏好读写

static CGFloat DI15PrefFloat(NSString *key, CGFloat fallback) {
    CFStringRef v = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                              (__bridge CFStringRef)kDI15PrefsDomain);
    CGFloat result = fallback;
    if (v) {
        if (CFGetTypeID(v) == CFNumberGetTypeID()) {
            double d = 0;
            if (CFNumberGetValue((CFNumberRef)v, kCFNumberDoubleType, &d)) result = (CGFloat)d;
        }
        CFRelease(v);
    }
    return result;
}

static BOOL DI15PrefBool(NSString *key, BOOL fallback) {
    CFStringRef v = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                              (__bridge CFStringRef)kDI15PrefsDomain);
    BOOL result = fallback;
    if (v) {
        if (CFGetTypeID(v) == CFBooleanGetTypeID()) result = CFBooleanGetValue((CFBooleanRef)v);
        else if (CFGetTypeID(v) == CFNumberGetTypeID()) {
            int n = 0;
            CFNumberGetValue((CFNumberRef)v, kCFNumberIntType, &n);
            result = (n != 0);
        }
        CFRelease(v);
    }
    return result;
}

static void DI15PrefSetFloat(NSString *key, CGFloat value) {
    CFStringRef domain = (__bridge CFStringRef)kDI15PrefsDomain;
    CFNumberRef n = CFNumberCreate(NULL, kCFNumberDoubleType, &value);
    CFPreferencesSetAppValue((__bridge CFStringRef)key, n, domain);
    CFRelease(n);
    CFPreferencesAppSynchronize(domain);
}

#pragma mark - 尺寸配置（可运行时调整）

static CGFloat gDI15IslandWidth  = 160.0;
static CGFloat gDI15IslandHeight = 36.5;
static CGFloat gDI15IslandTop    = -3.0;
static CGFloat gDI15ExpandedTop  = 20.0;
static CGFloat gDI15NotificationDuration = 5.0;

// 上一轮读到的值，用于每秒比对新旧、变化才重排
static CGFloat gDI15LastWidth  = -1.0;
static CGFloat gDI15LastHeight = -1.0;
static CGFloat gDI15LastTop    = -999.0;
static CGFloat gDI15LastExpandedTop = -999.0;
static int gDI15LastEnabled = -1;

// 横屏相关
static BOOL gDI15IsLandscape = NO;      // 当前是否横屏
static BOOL gDI15NotchOnLeft = NO;      // 横屏时刘海在哪一侧
static BOOL gDI15HideInLandscape = YES; // 横屏不生效
static BOOL gDI15UseBlur = NO;          // 横幅背景：NO=纯黑 YES=毛玻璃

// 通知点按跳转的有效期：通知收起后一段时间内点胶囊仍能跳
static NSTimeInterval gDI15NotificationBundleUntil = 0;

// 上一次已知的设备物理方向。faceUp/faceDown 时沿用这个值。
static UIDeviceOrientation gDI15LastDeviceOrientation = UIDeviceOrientationPortrait;

static void DI15LoadGeometryPrefs(void) {
    gDI15IslandWidth  = DI15PrefFloat(@"islandWidth", 160.0);
    gDI15IslandHeight = DI15PrefFloat(@"islandHeight", 36.5);
    gDI15IslandTop    = DI15PrefFloat(@"islandTop", -3.0);
    gDI15ExpandedTop  = DI15PrefFloat(@"islandExpandedTop", 20.0);
    gDI15NotificationDuration = DI15PrefFloat(@"notificationDuration", 5.0);
    gDI15HideInLandscape = DI15PrefBool(@"hideInLandscape", YES);
    gDI15UseBlur = DI15PrefBool(@"useBlurBackground", NO);
    if (gDI15NotificationDuration < 1.0) gDI15NotificationDuration = 1.0;
    if (gDI15NotificationDuration > 30.0) gDI15NotificationDuration = 30.0;
    if (gDI15IslandWidth < 120.0) gDI15IslandWidth = 120.0;
    if (gDI15IslandWidth > 320.0) gDI15IslandWidth = 320.0;
    if (gDI15IslandHeight < 28.0) gDI15IslandHeight = 28.0;
    if (gDI15IslandHeight > 72.0) gDI15IslandHeight = 72.0;
    gDI15LastWidth = gDI15IslandWidth;
    gDI15LastHeight = gDI15IslandHeight;
    gDI15LastTop = gDI15IslandTop;
    gDI15LastExpandedTop = gDI15ExpandedTop;
}

#pragma mark - MediaRemote

typedef void (^DI15NowPlayingHandler)(CFDictionaryRef information);
typedef void (*DI15GetNowPlayingInfoFn)(dispatch_queue_t queue, DI15NowPlayingHandler handler);
typedef void (*DI15RegisterNowPlayingFn)(dispatch_queue_t queue);
typedef Boolean (*DI15SendCommandFn)(unsigned int command, id userInfo);

static void *gDI15MRHandle = NULL;
static DI15GetNowPlayingInfoFn gDI15GetNowPlayingInfo = NULL;
static DI15RegisterNowPlayingFn gDI15RegisterNowPlaying = NULL;
static DI15SendCommandFn gDI15SendCommand = NULL;

static CFStringRef DI15MRKey(const char *symbol) {
    if (!gDI15MRHandle) return NULL;
    void *addr = dlsym(gDI15MRHandle, symbol);
    if (!addr) return NULL;
    return *(CFStringRef *)addr;
}

static void DI15LoadMediaRemote(void) {
    if (gDI15MRHandle) return;
    gDI15MRHandle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote",
                           RTLD_LAZY | RTLD_LOCAL);
    if (!gDI15MRHandle) {
        DI15Log(@"MediaRemote dlopen 失败: %s", dlerror());
        return;
    }
    gDI15GetNowPlayingInfo = (DI15GetNowPlayingInfoFn)dlsym(gDI15MRHandle, "MRMediaRemoteGetNowPlayingInfo");
    gDI15RegisterNowPlaying = (DI15RegisterNowPlayingFn)dlsym(gDI15MRHandle, "MRMediaRemoteRegisterForNowPlayingNotifications");
    gDI15SendCommand = (DI15SendCommandFn)dlsym(gDI15MRHandle, "MRMediaRemoteSendCommand");
}

static void DI15SendMediaCommand(int command);

// 2 = 播放/暂停，4 = 下一首，5 = 上一首
static void DI15SendMediaCommand(int command) {
    if (!gDI15SendCommand) {
        DI15Log(@"媒体命令 %d 跳过：MRMediaRemoteSendCommand 不可用", command);
        return;
    }
    @try {
        gDI15SendCommand((unsigned int)command, nil);
        DI15Log(@"媒体命令 %d 已发送", command);
    } @catch (__unused NSException *exception) {
        DI15Log(@"媒体命令 %d 异常", command);
    }
}

#pragma mark - 胶囊视图

typedef NS_ENUM(NSInteger, DI15State) {
    DI15StateCollapsed = 0,
    DI15StateExpanded  = 1,
};

@class DI15CapsuleView;

static void DI15OpenBundleID(NSString *bundleID);

@interface DI15CapsuleView : UIView
@property (nonatomic, assign) DI15State state;
@property (nonatomic, assign) BOOL isPlaying;
@property (nonatomic, assign) BOOL showsMediaControls;
// 当前显示的通知来源 bundleID，非空时点击胶囊 = 跳到对应 App
@property (nonatomic, copy) NSString *notificationBundleID;
- (void)setTitle:(NSString *)title subtitle:(NSString *)subtitle image:(UIImage *)image;
- (void)updateClockIfIdle;
- (void)layoutForWindowBounds:(CGRect)bounds animated:(BOOL)animated;
- (void)showExpandedWithAutoCollapse:(NSTimeInterval)delay;
@end

@interface DI15CapsuleView ()
- (void)setContentAlpha:(CGFloat)alpha;
- (UIButton *)controlButtonWithSymbol:(NSString *)symbol action:(SEL)action;
- (void)handlePrevButton;
- (void)handlePlayButton;
- (void)handleNextButton;
- (void)expandAnimated;
- (void)collapseAnimated;
- (void)handleTap;
- (void)handleTapGesture:(UITapGestureRecognizer *)gesture;
- (void)handleDoubleTapGesture:(UITapGestureRecognizer *)gesture;
- (void)handleLongPress:(UILongPressGestureRecognizer *)gesture;
- (void)applyCalibrationLabel;
- (void)applyBackgroundForExpanded:(BOOL)expanded animated:(BOOL)animated;
- (CGRect)collapsedFrameForBounds:(CGRect)bounds;
- (CGRect)expandedFrameForBounds:(CGRect)bounds;
@end

@implementation DI15CapsuleView {
    UIView *_artworkWrap;
    UIImageView *_artworkView;
    UILabel *_placeholderLabel;
    UILabel *_titleLabel;
    UILabel *_subtitleLabel;
    UILabel *_idleLabel;
    UIView *_controlsWrap;
    UIVisualEffectView *_blurView;
    UIView *_backgroundView;
    UIButton *_prevButton;
    UIButton *_playButton;
    UIButton *_nextButton;
    UITapGestureRecognizer *_singleTap;
    UITapGestureRecognizer *_doubleTap;
    NSTimer *_collapseTimer;
    BOOL _calibrating;
    NSInteger _calibrationTaps;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        // 收起时纯黑（要跟刘海连成一体），展开时换成毛玻璃
        self.backgroundColor = [UIColor clearColor];
        self.layer.cornerRadius = 19.0;
        self.layer.masksToBounds = YES;
        self.userInteractionEnabled = YES;

        _blurView = [[UIVisualEffectView alloc] initWithEffect:
                     [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark]];
        _blurView.userInteractionEnabled = NO;
        _blurView.alpha = 0.0;
        [self addSubview:_blurView];

        _backgroundView = [[UIView alloc] initWithFrame:CGRectZero];
        _backgroundView.backgroundColor = [UIColor blackColor];
        _backgroundView.userInteractionEnabled = NO;
        [self addSubview:_backgroundView];

        // 单击识别器常驻；双击只在校准模式里临时挂上
        // 常驻双击会让每次单击都等 0.35 秒（等双击失败），手感明显发滞
        _singleTap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                             action:@selector(handleTapGesture:)];
        [self addGestureRecognizer:_singleTap];

        _doubleTap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                             action:@selector(handleDoubleTapGesture:)];
        _doubleTap.numberOfTapsRequired = 2;

        UILongPressGestureRecognizer *press = [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                                                            action:@selector(handleLongPress:)];
        press.minimumPressDuration = 0.8;
        [self addGestureRecognizer:press];

        _artworkWrap = [[UIView alloc] initWithFrame:CGRectZero];
        _artworkWrap.backgroundColor = [UIColor colorWithWhite:0.16 alpha:1.0];
        _artworkWrap.layer.masksToBounds = YES;
        _artworkWrap.userInteractionEnabled = NO;
        [self addSubview:_artworkWrap];

        _artworkView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _artworkView.contentMode = UIViewContentModeScaleAspectFill;
        _artworkView.userInteractionEnabled = NO;
        [_artworkWrap addSubview:_artworkView];

        // 拿不到封面时的占位音符，避免左侧空一块
        _placeholderLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _placeholderLabel.text = @"\u266a";
        _placeholderLabel.textColor = [UIColor colorWithWhite:0.78 alpha:1.0];
        _placeholderLabel.font = [UIFont systemFontOfSize:22.0 weight:UIFontWeightSemibold];
        _placeholderLabel.textAlignment = NSTextAlignmentCenter;
        [_artworkWrap addSubview:_placeholderLabel];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.textColor = [UIColor whiteColor];
        _titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.userInteractionEnabled = NO;
        [self addSubview:_titleLabel];

        _subtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _subtitleLabel.textColor = [UIColor colorWithWhite:0.62 alpha:1.0];
        _subtitleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightRegular];
        _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _subtitleLabel.userInteractionEnabled = NO;
        [self addSubview:_subtitleLabel];

        _idleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _idleLabel.textColor = [UIColor colorWithWhite:0.85 alpha:1.0];
        _idleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
        _idleLabel.textAlignment = NSTextAlignmentCenter;
        _idleLabel.userInteractionEnabled = NO;
        [self addSubview:_idleLabel];

        _controlsWrap = [[UIView alloc] initWithFrame:CGRectZero];
        _controlsWrap.userInteractionEnabled = YES;
        _controlsWrap.hidden = YES;
        [self addSubview:_controlsWrap];

        _prevButton = [self controlButtonWithSymbol:@"backward.fill" action:@selector(handlePrevButton)];
        _playButton = [self controlButtonWithSymbol:@"play.fill" action:@selector(handlePlayButton)];
        _nextButton = [self controlButtonWithSymbol:@"forward.fill" action:@selector(handleNextButton)];
        [_controlsWrap addSubview:_prevButton];
        [_controlsWrap addSubview:_playButton];
        [_controlsWrap addSubview:_nextButton];

        [self applyBackgroundForExpanded:NO animated:NO];
        [self setContentAlpha:0.0];
        [self updateClockIfIdle];
    }
    return self;
}

- (void)setContentAlpha:(CGFloat)alpha {
    _artworkWrap.alpha = alpha;
    _titleLabel.alpha = alpha;
    _subtitleLabel.alpha = alpha;
    _idleLabel.alpha = alpha;
    _controlsWrap.alpha = alpha;
}

- (UIButton *)controlButtonWithSymbol:(NSString *)symbol action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImage *image = [UIImage systemImageNamed:symbol];
    [button setImage:image forState:UIControlStateNormal];
    button.tintColor = [UIColor whiteColor];
    button.userInteractionEnabled = YES;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)setIsPlaying:(BOOL)isPlaying {
    _isPlaying = isPlaying;
    NSString *symbol = isPlaying ? @"pause.fill" : @"play.fill";
    UIImage *image = [UIImage systemImageNamed:symbol];
    if (image) [_playButton setImage:image forState:UIControlStateNormal];
}

- (void)handlePrevButton {
    DI15SendMediaCommand(5);
}

- (void)handlePlayButton {
    DI15SendMediaCommand(2);
}

- (void)handleNextButton {
    DI15SendMediaCommand(4);
}

- (void)setTitle:(NSString *)title subtitle:(NSString *)subtitle image:(UIImage *)image {
    _titleLabel.text = title;
    _subtitleLabel.text = subtitle;
    _artworkView.image = image;
    _artworkView.hidden = (image == nil);
    _placeholderLabel.hidden = (image != nil);
    _artworkWrap.hidden = (title.length == 0);
    // 有标题就不再显示中间的时间，否则两行字会叠在一起
    _idleLabel.hidden = (title.length > 0);
    [self setNeedsLayout];
}

- (void)updateClockIfIdle {
    if (_calibrating) return;
    if (_titleLabel.text.length > 0) {
        if (!_idleLabel.hidden) _idleLabel.hidden = YES;
        return;
    }
    if (_idleLabel.hidden) _idleLabel.hidden = NO;

    static NSDateFormatter *clockFormatter = nil;
    if (!clockFormatter) {
        clockFormatter = [[NSDateFormatter alloc] init];
        clockFormatter.dateFormat = @"HH:mm";
    }
    NSString *now = [clockFormatter stringFromDate:[NSDate date]];
    if (![_idleLabel.text isEqualToString:now]) {
        _idleLabel.text = now;
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;

    _blurView.frame = self.bounds;
    _backgroundView.frame = self.bounds;

    if (self.state == DI15StateExpanded) {
        self.layer.cornerRadius = MIN(28.0, h / 2.0);
        CGFloat side = MIN(56.0, h - 24.0);
        if (side < 24.0) side = 24.0;
        _artworkWrap.frame = CGRectMake(16.0, (h - side) / 2.0, side, side);
        _artworkWrap.layer.cornerRadius = side * 0.25;
        _artworkView.frame = _artworkWrap.bounds;
        _placeholderLabel.frame = _artworkWrap.bounds;

        // 控制按钮占右侧固定宽度，文字区让出来
        CGFloat controlsW = self.showsMediaControls ? 114.0 : 0.0;
        _controlsWrap.hidden = !self.showsMediaControls;
        if (self.showsMediaControls) {
            CGFloat bw = 34.0, gap = 6.0;
            _controlsWrap.frame = CGRectMake(w - controlsW - 6.0, (h - 34.0) / 2.0, controlsW, 34.0);
            _prevButton.frame = CGRectMake(0.0, 0.0, bw, 34.0);
            _playButton.frame = CGRectMake(bw + gap, 0.0, bw, 34.0);
            _nextButton.frame = CGRectMake((bw + gap) * 2.0, 0.0, bw, 34.0);
        } else {
            _controlsWrap.frame = CGRectZero;
        }

        // 没有图标时不占位，文字直接从左边开始
        CGFloat textX = _artworkWrap.hidden ? 18.0 : (16.0 + side + 12.0);
        CGFloat textW = w - textX - 16.0 - controlsW;
        if (textW < 40.0) textW = 40.0;
        _titleLabel.frame = CGRectMake(textX, h / 2.0 - 16.0, textW, 19.0);
        _subtitleLabel.frame = CGRectMake(textX, h / 2.0 + 4.0, textW, 15.0);
        _idleLabel.frame = CGRectMake(14.0, 0.0, w - 28.0, h);
    } else {
        _controlsWrap.frame = CGRectZero;
        _controlsWrap.hidden = YES;
        self.layer.cornerRadius = h / 2.0;
        _artworkWrap.frame = CGRectZero;
        _titleLabel.frame = CGRectZero;
        _subtitleLabel.frame = CGRectZero;
        _idleLabel.frame = CGRectZero;
    }
}

#pragma mark 手势

- (void)handleTapGesture:(UITapGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateRecognized) return;
    if (_calibrating) {
        _calibrationTaps++;
        gDI15IslandWidth += 3.0;
        if (gDI15IslandWidth > 300.0) gDI15IslandWidth = 140.0;
        [self layoutForWindowBounds:self.window.bounds animated:NO];
        [self applyCalibrationLabel];
        return;
    }
    [self handleTap];
}

- (void)handleDoubleTapGesture:(UITapGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateRecognized) return;
    if (!_calibrating) return;
    gDI15IslandHeight += 2.0;
    if (gDI15IslandHeight > 64.0) gDI15IslandHeight = 30.0;
    [self layoutForWindowBounds:self.window.bounds animated:NO];
    [self applyCalibrationLabel];
}

- (void)handleTap {
    DI15Log(@"胶囊被点 state=%d bundle=%@ 剩余=%.0fs",
            (int)self.state, self.notificationBundleID ?: @"(无)",
            gDI15NotificationBundleUntil - CFAbsoluteTimeGetCurrent());

    // 岛上显示的是通知时，点击直接跳到对应 App（收起后 30 秒内仍有效）
    BOOL notificationAlive = (self.notificationBundleID.length > 0 &&
                              CFAbsoluteTimeGetCurrent() < gDI15NotificationBundleUntil);
    if (notificationAlive) {
        NSString *bundleID = [self.notificationBundleID copy];
        DI15OpenBundleID(bundleID);
        [self collapseAnimated];
        return;
    }
    if (self.state == DI15StateCollapsed) [self expandAnimated];
    else [self collapseAnimated];
}

- (void)handleLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;

    if (!_calibrating) {
        _calibrating = YES;
        _calibrationTaps = 0;
        [_singleTap requireGestureRecognizerToFail:_doubleTap];
        [self addGestureRecognizer:_doubleTap];
        [self expandAnimated];
        [self applyCalibrationLabel];
        DI15Log(@"进入校准模式 当前 W=%.0f H=%.0f top=%.0f", gDI15IslandWidth, gDI15IslandHeight, gDI15IslandTop);
        return;
    }

    DI15PrefSetFloat(@"islandWidth", gDI15IslandWidth);
    DI15PrefSetFloat(@"islandHeight", gDI15IslandHeight);
    DI15PrefSetFloat(@"islandTop", gDI15IslandTop);
    DI15Log(@"校准保存 W=%.0f H=%.0f（点击 %ld 次）", gDI15IslandWidth, gDI15IslandHeight, (long)_calibrationTaps);
    _calibrating = NO;
    [self removeGestureRecognizer:_doubleTap];
    [self setTitle:@"已保存" subtitle:[NSString stringWithFormat:@"宽 %.0f 高 %.0f", gDI15IslandWidth, gDI15IslandHeight] image:nil];
    [self collapseAnimated];
}

// 背景样式：黑 or 毛玻璃。收起态用毛玻璃会透出壁纸，
// 所以收起时毛玻璃只给六成不透明度，黑色压到一半，既能看出质感又不至于断开。
- (void)applyBackgroundForExpanded:(BOOL)expanded animated:(BOOL)animated {
    CGFloat blurAlpha = 0.0;
    CGFloat blackAlpha = 1.0;

    if (gDI15UseBlur) {
        if (expanded) {
            blurAlpha = 1.0;
            blackAlpha = 0.35;
        } else {
            blurAlpha = 0.62;
            blackAlpha = 0.55;
        }
    } else {
        blurAlpha = 0.0;
        blackAlpha = 1.0;
    }

    if (animated) {
        _blurView.alpha = blurAlpha;
        _backgroundView.alpha = blackAlpha;
    } else {
        [UIView performWithoutAnimation:^{
            _blurView.alpha = blurAlpha;
            _backgroundView.alpha = blackAlpha;
        }];
    }
}

- (void)applyCalibrationLabel {
    _titleLabel.text = [NSString stringWithFormat:@"宽 %.0f", gDI15IslandWidth];
    _subtitleLabel.text = [NSString stringWithFormat:@"高 %.0f · 点+3 双击+2 长按存", gDI15IslandHeight];
    _artworkWrap.hidden = YES;
    _titleLabel.alpha = 1.0;
    _subtitleLabel.alpha = 1.0;
    _idleLabel.alpha = 0.0;
}

#pragma mark 布局

- (CGRect)collapsedFrameForBounds:(CGRect)bounds {
    CGFloat w = gDI15IslandWidth;
    CGFloat h = gDI15IslandHeight;
    if (bounds.size.width > bounds.size.height) {
        // 横屏：贴着刘海那一侧，垂直居中
        CGFloat x = gDI15NotchOnLeft ? 0.0 : (bounds.size.width - w);
        return CGRectMake(x, floor((bounds.size.height - h) / 2.0), w, h);
    }
    return CGRectMake(floor((bounds.size.width - w) / 2.0), gDI15IslandTop, w, h);
}

- (CGRect)expandedFrameForBounds:(CGRect)bounds {
    CGFloat w = MIN(340.0, bounds.size.width - 32.0);
    CGFloat h = 96.0;
    if (bounds.size.width > bounds.size.height) {
        CGFloat x = gDI15NotchOnLeft ? 0.0 : (bounds.size.width - w);
        return CGRectMake(x, floor((bounds.size.height - h) / 2.0), w, h);
    }
    return CGRectMake(floor((bounds.size.width - w) / 2.0), gDI15ExpandedTop, w, h);
}

- (void)layoutForWindowBounds:(CGRect)bounds animated:(BOOL)animated {
    if (self.state == DI15StateExpanded) {
        CGRect target = [self expandedFrameForBounds:bounds];
        if (animated) {
            [UIView animateWithDuration:0.3 animations:^{ self.frame = target; [self layoutIfNeeded]; }];
        } else {
            self.frame = target;
            [self layoutIfNeeded];
        }
    } else {
        CGRect target = [self collapsedFrameForBounds:bounds];
        if (animated) {
            [UIView animateWithDuration:0.3 animations:^{ self.frame = target; [self layoutIfNeeded]; }];
        } else {
            self.frame = target;
            [self layoutIfNeeded];
        }
    }
}

- (void)expandAnimated {
    [_collapseTimer invalidate];
    _collapseTimer = nil;

    [self updateClockIfIdle];
    self.state = DI15StateExpanded;

    CGRect target = [self expandedFrameForBounds:self.window.bounds];
    [self setContentAlpha:0.0];

    // 先撑开容器，内容快速跟上（硬一点，接近真机手感）
    [UIView animateWithDuration:0.28
                          delay:0.0
         usingSpringWithDamping:0.86
          initialSpringVelocity:1.6
                        options:(UIViewAnimationOptionBeginFromCurrentState |
                                 UIViewAnimationOptionAllowUserInteraction)
                     animations:^{
        self.frame = target;
        [self applyBackgroundForExpanded:YES animated:NO];
        [self layoutIfNeeded];
    } completion:nil];

    [UIView animateWithDuration:0.12
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseOut
                     animations:^{
        [self setContentAlpha:1.0];
    } completion:nil];
}

- (void)collapseAnimated {
    [_collapseTimer invalidate];
    _collapseTimer = nil;

    // 内容先快速淡出，容器随后回缩
    [UIView animateWithDuration:0.10
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseIn
                     animations:^{
        [self setContentAlpha:0.0];
    } completion:nil];

    self.state = DI15StateCollapsed;
    // 不清 notificationBundleID：通知收起后点胶囊仍能跳到对应 App
    CGRect target = [self collapsedFrameForBounds:self.window.bounds];

    [UIView animateWithDuration:0.26
                          delay:0.04
         usingSpringWithDamping:0.90
          initialSpringVelocity:1.2
                        options:(UIViewAnimationOptionBeginFromCurrentState |
                                 UIViewAnimationOptionAllowUserInteraction)
                     animations:^{
        self.frame = target;
        [self applyBackgroundForExpanded:NO animated:NO];
        [self layoutIfNeeded];
    } completion:nil];
}

- (void)showExpandedWithAutoCollapse:(NSTimeInterval)delay {
    if (_calibrating) return;
    [self expandAnimated];
    __weak DI15CapsuleView *weakSelf = self;
    _collapseTimer = [NSTimer scheduledTimerWithTimeInterval:delay
                                                     repeats:NO
                                                       block:^(NSTimer *timer) {
        DI15CapsuleView *strongSelf = weakSelf;
        if (strongSelf && strongSelf.state == DI15StateExpanded && !strongSelf->_calibrating) {
            [strongSelf collapseAnimated];
        }
    }];
}

- (void)dealloc {
    [_collapseTimer invalidate];
}

@end

#pragma mark - 窗口

@interface DI15Window : UIWindow
@property (nonatomic, strong) DI15CapsuleView *capsule;
@end

@implementation DI15Window

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || self.alpha < 0.01 || !self.capsule) return nil;
    CGPoint local = [self.capsule convertPoint:point fromView:self];
    if (!CGRectContainsPoint(self.capsule.bounds, local)) return nil;

    // 只有展开且显示播放按钮时，才让按钮自己吃点击。
    // 其余情况必须返回 capsule 本身，返回子视图的话手势识别器收不到事件，
    // 表现就是「只有点到图标那块才响应」。
    if (self.capsule.showsMediaControls && self.capsule.state == DI15StateExpanded) {
        return [self.capsule hitTest:local withEvent:event];
    }
    return self.capsule;
}

@end

static DI15Window *gDI15Window = nil;
static DI15CapsuleView *gDI15Capsule = nil;
// 通知展示期间的截止时间，用来挡住媒体刷新把通知内容顶掉
static NSTimeInterval gDI15NotificationUntil = 0;
static NSTimer *gDI15Ticker = nil;
static BOOL gDI15DidSetup = NO;
static BOOL gDI15HookedNotifications = NO;

#pragma mark - 媒体

static void DI15ApplyMedia(NSString *title, NSString *artist, UIImage *artwork, BOOL playing) {
    if (!gDI15Capsule) return;

    // 通知正在岛上展示时，媒体刷新不能覆盖它
    if (CFAbsoluteTimeGetCurrent() < gDI15NotificationUntil) {
        return;
    }

    [gDI15Capsule setTitle:title subtitle:artist image:artwork];
    // 有效期过了才清掉跳转目标，避免媒体轮询把刚到的通知顶掉
    if (CFAbsoluteTimeGetCurrent() >= gDI15NotificationBundleUntil) {
        gDI15Capsule.notificationBundleID = nil;
    }
    gDI15Capsule.isPlaying = playing;
    gDI15Capsule.showsMediaControls = (title.length > 0);
    [gDI15Capsule setNeedsLayout];
}

static void DI15RequestNowPlaying(void) {
    if (!gDI15GetNowPlayingInfo) return;

    gDI15GetNowPlayingInfo(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(CFDictionaryRef information) {
        if (!information) {
            dispatch_async(dispatch_get_main_queue(), ^{
                DI15ApplyMedia(nil, nil, nil, NO);
            });
            return;
        }
        NSDictionary *info = (__bridge NSDictionary *)information;
        CFStringRef kTitle = DI15MRKey("kMRMediaRemoteNowPlayingInfoTitle");
        CFStringRef kArtist = DI15MRKey("kMRMediaRemoteNowPlayingInfoArtist");
        CFStringRef kArtwork = DI15MRKey("kMRMediaRemoteNowPlayingInfoArtworkData");
        CFStringRef kRate = DI15MRKey("kMRMediaRemoteNowPlayingInfoPlaybackRate");

        NSString *title = nil;
        NSString *artist = nil;
        NSData *artworkData = nil;
        BOOL playing = NO;
        if (kTitle) {
            id v = info[(__bridge NSString *)kTitle];
            if ([v isKindOfClass:[NSString class]]) title = v;
        }
        if (kArtist) {
            id v = info[(__bridge NSString *)kArtist];
            if ([v isKindOfClass:[NSString class]]) artist = v;
        }
        if (kArtwork) {
            id v = info[(__bridge NSString *)kArtwork];
            if ([v isKindOfClass:[NSData class]]) artworkData = v;
        }
        if (kRate) {
            id v = info[(__bridge NSString *)kRate];
            if ([v isKindOfClass:[NSNumber class]]) playing = ([v doubleValue] > 0.01);
        }
        UIImage *artwork = nil;
        if (artworkData.length > 0) artwork = [UIImage imageWithData:artworkData];

        dispatch_async(dispatch_get_main_queue(), ^{
            DI15ApplyMedia(title, artist, artwork, playing);
        });
    });
}

static void DI15MediaChangedCallback(CFNotificationCenterRef center,
                                     void *observer,
                                     CFNotificationName name,
                                     const void *object,
                                     CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        DI15RequestNowPlaying();
    });
}

#pragma mark - 通知内容提取

static NSString *DI15SafeString(id value) {
    if ([value isKindOfClass:[NSString class]] && [(NSString *)value length] > 0) return value;
    return nil;
}

// 用 UIKit 私有的 App 图标接口取图标；拿不到返回 nil（岛上就不显示图标位）
typedef UIImage *(*DI15AppIconFn)(id, SEL, NSString *, int, CGFloat);

static UIImage *DI15AppIconForBundle(NSString *bundleID) {
    if (bundleID.length == 0) return nil;

    static SEL iconSel = NULL;
    static DI15AppIconFn iconFn = NULL;
    static BOOL resolved = NO;
    if (!resolved) {
        resolved = YES;
        iconSel = NSSelectorFromString(@"_applicationIconImageForBundleIdentifier:format:scale:");
        if (iconSel && [[UIImage class] respondsToSelector:iconSel]) {
            Method m = class_getClassMethod([UIImage class], iconSel);
            if (m) iconFn = (DI15AppIconFn)method_getImplementation(m);
        }
        DI15Log(@"App 图标接口 %s", iconFn ? "可用" : "不可用");
    }
    if (!iconFn) return nil;

    UIImage *icon = nil;
    @try {
        icon = iconFn([UIImage class], iconSel, bundleID, 2, 3.0);
    } @catch (__unused NSException *exception) {
        icon = nil;
    }
    return icon;
}

static void DI15ExtractNotification(id request, NSString **titleOut, NSString **messageOut, UIImage **iconOut, NSString **bundleIDOut) {
    NSString *title = nil;
    NSString *message = nil;
    UIImage *icon = nil;
    NSString *bundleID = nil;

    @try {
        id content = nil;
        if ([request respondsToSelector:@selector(content)]) {
            content = [request performSelector:@selector(content)];
        }
        if (content) {
            if ([content respondsToSelector:@selector(title)]) {
                title = DI15SafeString([content performSelector:@selector(title)]);
            }
            if ([content respondsToSelector:@selector(message)]) {
                message = DI15SafeString([content performSelector:@selector(message)]);
            }
            if (message.length == 0 && [content respondsToSelector:@selector(header)]) {
                message = DI15SafeString([content performSelector:@selector(header)]);
            }
            if ([content respondsToSelector:@selector(icon)]) {
                id iconObject = [content performSelector:@selector(icon)];
                if ([iconObject isKindOfClass:[UIImage class]]) icon = iconObject;
            }
        }
        if ([request respondsToSelector:@selector(sectionIdentifier)]) {
            id section = [request performSelector:@selector(sectionIdentifier)];
            if ([section isKindOfClass:[NSString class]]) {
                bundleID = section;
                if (title.length == 0) title = section;
            }
        }
    } @catch (NSException *exception) {
        DI15Log(@"提取通知异常: %@", exception);
    }

    if (titleOut) *titleOut = title;
    if (messageOut) *messageOut = message;
    if (iconOut) *iconOut = icon;
    if (bundleIDOut) *bundleIDOut = bundleID;
}

// 跳转到对应 App。
// 全程用 runtime 调用，不声明 @interface —— 只声明不实现的话
// [Cls method] 会生成 _OBJC_CLASS_$_Cls 引用，链接时找不到符号。
static void DI15OpenBundleID(NSString *bundleID) {
    if (bundleID.length == 0) return;
    DI15Log(@"跳转 App %@", bundleID);

    // 首选 FBSSystemService -openApplication:options:withResult:
    Class fbs = objc_getClass("FBSSystemService");
    SEL sharedSel = NSSelectorFromString(@"sharedService");
    SEL openSel = NSSelectorFromString(@"openApplication:options:withResult:");
    if (fbs && [fbs respondsToSelector:sharedSel] && [fbs instancesRespondToSelector:openSel]) {
        @try {
            id svc = ((id (*)(id, SEL))objc_msgSend)(fbs, sharedSel);
            if (svc) {
                ((void (*)(id, SEL, NSString *, NSDictionary *, id))objc_msgSend)(
                    svc, openSel, bundleID, @{}, ^(NSError *error) {
                        if (error) DI15Log(@"跳转失败 %@", error);
                    });
                return;
            }
        } @catch (NSException *exception) {
            DI15Log(@"FBSSystemService 异常: %@", exception);
        }
    }

    // 退化：LSApplicationWorkspace -openApplicationWithBundleID:
    Class ls = objc_getClass("LSApplicationWorkspace");
    SEL wsSel = NSSelectorFromString(@"defaultWorkspace");
    SEL lsOpenSel = NSSelectorFromString(@"openApplicationWithBundleID:");
    if (ls && [ls respondsToSelector:wsSel] && [ls instancesRespondToSelector:lsOpenSel]) {
        @try {
            id ws = ((id (*)(id, SEL))objc_msgSend)(ls, wsSel);
            if (ws) {
                BOOL ok = ((BOOL (*)(id, SEL, NSString *))objc_msgSend)(ws, lsOpenSel, bundleID);
                DI15Log(@"LSApplicationWorkspace 跳转 %@ 结果=%d", bundleID, (int)ok);
                return;
            }
        } @catch (NSException *exception) {
            DI15Log(@"LSApplicationWorkspace 异常: %@", exception);
        }
    }

    DI15Log(@"没有可用的跳转接口");
}

static void DI15ShowNotification(id request) {
    if (!gDI15Capsule) return;

    NSString *title = nil;
    NSString *message = nil;
    UIImage *icon = nil;
    NSString *bundleID = nil;
    DI15ExtractNotification(request, &title, &message, &icon, &bundleID);
    if (title.length == 0 && message.length == 0) return;

    if (!icon) icon = DI15AppIconForBundle(bundleID);

    DI15Log(@"通知接管 title=%@ msg=%@ icon=%@ bundle=%@",
            title ?: @"(空)", message ?: @"(空)", icon ? @"有" : @"无", bundleID ?: @"?");

    gDI15Capsule.showsMediaControls = NO;
    [gDI15Capsule setTitle:title ?: @"通知" subtitle:message image:icon];
    gDI15Capsule.notificationBundleID = bundleID;
    gDI15NotificationBundleUntil = CFAbsoluteTimeGetCurrent() + 30.0;

    // 通知展示期间冻结媒体刷新，否则后台每 5 秒一次的 nowPlaying 查询
    // 会把通知内容顶掉、变成居中的时间
    gDI15NotificationUntil = CFAbsoluteTimeGetCurrent() + gDI15NotificationDuration + 1.0;
    DI15Log(@"通知锁定媒体刷新 %.0f 秒", gDI15NotificationDuration + 1.0);

    [gDI15Capsule showExpandedWithAutoCollapse:gDI15NotificationDuration];
}

#pragma mark - 通知 hook

@interface NCNotificationRequest : NSObject
@property (nonatomic, readonly) id content;
@property (nonatomic, readonly) NSString *sectionIdentifier;
@end

@interface NCNotificationViewController : UIViewController
@property (nonatomic, copy) NCNotificationRequest *notificationRequest;
@end

@interface NCNotificationShortLookViewController : NCNotificationViewController
@end

// 通知中心 / 锁屏里的 ShortLook 也会走 viewWillAppear，
// 在那里隐藏视图会导致列表里的通知变透明，必须排除
static BOOL DI15IsNotificationCenterContext(UIViewController *vc) {
    if (!vc) return NO;

    UIView *view = vc.view.superview;
    while (view) {
        NSString *cls = NSStringFromClass([view class]);
        if ([cls containsString:@"NotificationList"] ||
            [cls containsString:@"CoverSheet"] ||
            [cls containsString:@"LongLook"]) {
            return YES;
        }
        view = view.superview;
    }

    UIViewController *parent = vc.parentViewController;
    while (parent) {
        NSString *cls = NSStringFromClass([parent class]);
        if ([cls containsString:@"NotificationList"] ||
            [cls containsString:@"CoverSheet"] ||
            [cls containsString:@"LongLook"]) {
            return YES;
        }
        parent = parent.parentViewController;
    }
    return NO;
}

%group DI15NotificationHooks

%hook NCNotificationShortLookViewController

- (void)viewWillAppear:(BOOL)animated {
    %orig;
    @try {
        if (!DI15PrefBool(@"notifyEnabled", YES)) return;

        // 通知中心 / 锁屏里不接管，只让横幅进岛
        if (DI15IsNotificationCenterContext(self)) {
            self.view.hidden = NO;
            self.view.alpha = 1.0;
            return;
        }

        NCNotificationRequest *request = nil;
        if ([self respondsToSelector:@selector(notificationRequest)]) {
            request = [self notificationRequest];
        }
        if (!request) return;

        // 只隐藏这个 VC 自己的视图，不碰系统 banner 容器
        self.view.hidden = YES;
        self.view.alpha = 0.0;

        // 系统有时在 viewDidAppear 之后自己又把横幅显示出来（表现为
        // 岛上内容后面透出一截原生横幅），这里补两刀压住。
        UIViewController *target = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            target.view.hidden = YES;
            target.view.alpha = 0.0;
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            target.view.hidden = YES;
            target.view.alpha = 0.0;
        });

        DI15ShowNotification(request);
    } @catch (NSException *exception) {
        DI15Log(@"通知 hook 异常: %@", exception);
        self.view.hidden = NO;
        self.view.alpha = 1.0;
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    %orig;
    @try {
        // 这里故意不恢复 visible。
        // 一恢复，横幅收起瞬间原生横幅会闪出来（用户看到的「残影」）。
        // 复用时 viewWillAppear 会重新判定：通知中心/锁屏场景走强制恢复分支。
        DI15Log(@"横幅 VC 将消失，保持隐藏");
    } @catch (__unused NSException *exception) {
    }
}

%end

%end

static BOOL DI15ClassResponds(Class cls, SEL sel) {
    if (!cls) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    const char *enc = method_getTypeEncoding(m);
    if (!enc) return NO;
    // v20@0:8B16 = 返回 void、一个 BOOL 参数（arm64 BOOL 编码为 B，旧的为 c）
    if (strncmp(enc, "v20@0:8", 7) != 0) return NO;
    return (enc[7] == 'B' || enc[7] == 'c');
}

static void DI15InstallNotificationHooks(void) {
    if (gDI15HookedNotifications) return;

    Class cls = objc_getClass("NCNotificationShortLookViewController");
    if (!cls) {
        DI15Log(@"通知 hook 跳过：NCNotificationShortLookViewController 不存在");
        return;
    }
    if (!DI15ClassResponds(cls, @selector(viewWillAppear:))) {
        DI15Log(@"通知 hook 跳过：viewWillAppear: 签名不匹配");
        return;
    }

    gDI15HookedNotifications = YES;
    %init(DI15NotificationHooks);
    DI15Log(@"通知 hook 已挂载");
}

#pragma mark - 布局

static void DI15Relayout(BOOL animated) {
    if (!gDI15Capsule || !gDI15Window) return;
    [gDI15Capsule layoutForWindowBounds:gDI15Window.bounds animated:animated];
}

// 设置轮询：磁盘读放后台队列，主线程只做比较和重排
static BOOL gDI15PrefsPolling = NO;

static void DI15CheckPrefsChanged(void) {
    if (!gDI15Window || !gDI15Capsule) return;
    if (gDI15PrefsPolling) return;
    gDI15PrefsPolling = YES;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        CFPreferencesAppSynchronize((__bridge CFStringRef)kDI15PrefsDomain);
        __block CGFloat w = DI15PrefFloat(@"islandWidth", gDI15IslandWidth);
        __block CGFloat h = DI15PrefFloat(@"islandHeight", gDI15IslandHeight);
        __block CGFloat t = DI15PrefFloat(@"islandTop", gDI15IslandTop);
        __block CGFloat et = DI15PrefFloat(@"islandExpandedTop", gDI15ExpandedTop);
        __block CGFloat d = DI15PrefFloat(@"notificationDuration", gDI15NotificationDuration);
        __block int enabled = DI15PrefBool(@"enabled", YES) ? 1 : 0;
        __block int hideLandscape = DI15PrefBool(@"hideInLandscape", YES) ? 1 : 0;
        __block int useBlur = DI15PrefBool(@"useBlurBackground", NO) ? 1 : 0;

        dispatch_async(dispatch_get_main_queue(), ^{
            gDI15PrefsPolling = NO;

            if (!gDI15Window || !gDI15Capsule) return;

            if (enabled != gDI15LastEnabled) {
                gDI15LastEnabled = enabled;
                DI15Log(@"prefs: enabled=%d", enabled);
            }
            if (!enabled) return;

            if (w < 120.0) w = 120.0;
            if (w > 320.0) w = 320.0;
            if (h < 28.0) h = 28.0;
            if (h > 72.0) h = 72.0;
            if (d < 1.0) d = 1.0;
            if (d > 30.0) d = 30.0;

            gDI15NotificationDuration = d;
            gDI15HideInLandscape = (hideLandscape != 0);
            if (useBlur != (gDI15UseBlur ? 1 : 0)) {
                gDI15UseBlur = (useBlur != 0);
                DI15Log(@"prefs: 毛玻璃背景=%d", useBlur);
                if (gDI15Capsule) {
                    [gDI15Capsule applyBackgroundForExpanded:(gDI15Capsule.state == DI15StateExpanded)
                                                    animated:YES];
                }
            }

            if (fabs(w - gDI15LastWidth) < 0.01 &&
                fabs(h - gDI15LastHeight) < 0.01 &&
                fabs(t - gDI15LastTop) < 0.01 &&
                fabs(et - gDI15LastExpandedTop) < 0.01) {
                return;
            }

            gDI15IslandWidth = w;
            gDI15IslandHeight = h;
            gDI15IslandTop = t;
            gDI15ExpandedTop = et;
            gDI15LastWidth = w;
            gDI15LastHeight = h;
            gDI15LastTop = t;
            gDI15LastExpandedTop = et;

            DI15Log(@"prefs: 宽=%.0f 高=%.1f top=%.1f 展开top=%.0f 停留=%.0f", w, h, t, et, d);
            DI15Relayout(YES);
        });
    });
}

static BOOL DI15IsScreenCaptured(void) {
    static SEL captureSel = NULL;
    static BOOL supported = NO;
    static BOOL resolved = NO;
    if (!resolved) {
        resolved = YES;
        captureSel = NSSelectorFromString(@"isCaptured");
        supported = (captureSel != NULL) && [[UIScreen mainScreen] respondsToSelector:captureSel];
        DI15Log(@"isCaptured 接口 %s", supported ? "可用" : "不可用");
    }
    if (!supported) return NO;
    typedef BOOL (*DI15CaptureFn)(id, SEL);
    return ((DI15CaptureFn)objc_msgSend)([UIScreen mainScreen], captureSel);
}

// 是否横屏：只看设备物理方向。
// SpringBoard 里 UIApplication.statusBarOrientation 和
// windowScene.interfaceOrientation 实测都恒为 Portrait(1)（见诊断日志
// 「方向 iface=1 横屏=0 active=428x926」），完全不能用来判断，
// 所以这里是唯一可靠的信号。
static BOOL DI15IsLandscapeNow(void) {
    UIDeviceOrientation dev = [UIDevice currentDevice].orientation;
    if (dev == UIDeviceOrientationLandscapeLeft ||
        dev == UIDeviceOrientationLandscapeRight) {
        gDI15LastDeviceOrientation = dev;
        return YES;
    }
    if (dev == UIDeviceOrientationPortrait ||
        dev == UIDeviceOrientationPortraitUpsideDown) {
        gDI15LastDeviceOrientation = dev;
        return NO;
    }
    // faceUp / faceDown / unknown：沿用上一次，避免把手机平放当成竖屏
    return (gDI15LastDeviceOrientation == UIDeviceOrientationLandscapeLeft ||
            gDI15LastDeviceOrientation == UIDeviceOrientationLandscapeRight);
}

// 当前该用的窗口尺寸。
// UIScreen.bounds 永远返回竖屏 428x926，所以按物理方向自己换宽高，
// 不依赖任何系统「界面方向」值 —— 那些在 SpringBoard 里都是错的。
static CGRect DI15ActiveBounds(void) {
    CGRect base = [UIScreen mainScreen].bounds;
    CGFloat w = base.size.width;
    CGFloat h = base.size.height;
    if (DI15IsLandscapeNow()) {
        return CGRectMake(0, 0, MAX(w, h), MIN(w, h));
    }
    return CGRectMake(0, 0, MIN(w, h), MAX(w, h));
}

static void DI15HandleOrientationChange(void);

// 每秒兜底：漏掉方向通知、或 window frame 没跟上时自愈
static void DI15SyncOrientationIfNeeded(void) {
    if (!gDI15Window) return;
    CGRect active = DI15ActiveBounds();
    BOOL landscape = (active.size.width > active.size.height);
    if (landscape == gDI15IsLandscape &&
        CGSizeEqualToSize(gDI15Window.frame.size, active.size)) {
        return;
    }
    DI15HandleOrientationChange();
}

static void DI15ApplyVisibility(void) {
    if (!gDI15Window) return;

    BOOL enabled = (gDI15LastEnabled != 0);
    BOOL hideOnCapture = DI15PrefBool(@"hideWhenCaptured", YES);
    BOOL captured = hideOnCapture ? DI15IsScreenCaptured() : NO;
    // 横屏不生效：横屏时直接隐藏整个岛
    BOOL hideInLandscape = DI15PrefBool(@"hideInLandscape", YES);
    BOOL landscapeHidden = (gDI15IsLandscape && hideInLandscape);
    BOOL shouldHide = (!enabled) || captured || landscapeHidden;

    if (gDI15Window.hidden != shouldHide) {
        gDI15Window.hidden = shouldHide;
        DI15Log(@"可见性 hidden=%d enabled=%d captured=%d 横屏隐藏=%d",
                (int)shouldHide, (int)enabled, (int)captured, (int)landscapeHidden);
    }
}

#pragma mark - 截图时隐藏（全局扫描截图入口）

static NSMutableDictionary<NSString *, NSValue *> *gDI15ShotOrigIMPs = nil;

static void DI15ScreenshotHookIMP(id self, SEL _cmd) {
    NSString *name = NSStringFromSelector(_cmd);
    NSValue *value = gDI15ShotOrigIMPs[name];
    void (*orig)(id, SEL) = value ? (void (*)(id, SEL))[value pointerValue] : NULL;

    if (!DI15PrefBool(@"hideWhenScreenshot", YES)) {
        if (orig) orig(self, _cmd);
        return;
    }

    DI15Log(@"截图入口触发(无参) %@", name);
    if (gDI15Window && !gDI15Window.hidden) {
        gDI15Window.hidden = YES;
        [CATransaction flush];
        DI15Log(@"截图：隐藏岛");
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.06 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (orig) orig(self, _cmd);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            DI15ApplyVisibility();
        });
    });
}

static void DI15ShotWithCompletionHook(id self, SEL _cmd, id completion) {
    NSString *name = NSStringFromSelector(_cmd);
    NSValue *value = gDI15ShotOrigIMPs[name];
    void (*orig)(id, SEL, id) = value ? (void (*)(id, SEL, id))[value pointerValue] : NULL;

    if (!DI15PrefBool(@"hideWhenScreenshot", YES)) {
        if (orig) orig(self, _cmd, completion);
        return;
    }

    DI15Log(@"截图入口触发(block) %@", name);
    if (gDI15Window && !gDI15Window.hidden) {
        gDI15Window.hidden = YES;
        [CATransaction flush];
        DI15Log(@"截图：隐藏岛");
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.06 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (orig) orig(self, _cmd, completion);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            DI15ApplyVisibility();
        });
    });
}

static void DI15InstallScreenshotHooks(void) {
    static BOOL done = NO;
    if (done) return;
    done = YES;

    gDI15ShotOrigIMPs = [NSMutableDictionary dictionary];

    unsigned int classCount = 0;
    Class *classes = objc_copyClassList(&classCount);
    DI15Log(@"扫描 %u 个类找截图入口", classCount);

    NSInteger hooked = 0;
    for (unsigned int i = 0; i < classCount; i++) {
        Class cls = classes[i];
        const char *className = class_getName(cls);
        if (!className) continue;

        NSString *name = [NSString stringWithUTF8String:className];
        if (![name containsString:@"Screen"] && ![name containsString:@"Shot"]) continue;

        unsigned int count = 0;
        Method *methods = class_copyMethodList(cls, &count);
        for (unsigned int j = 0; j < count; j++) {
            SEL sel = method_getName(methods[j]);
            NSString *selectorName = NSStringFromSelector(sel);
            if ([selectorName rangeOfString:@"creenshot" options:NSCaseInsensitiveSearch].location == NSNotFound) {
                continue;
            }

            const char *enc = method_getTypeEncoding(methods[j]);
            if (!enc) continue;

            IMP orig = NULL;
            if (strncmp(enc, "v16@0:8", 7) == 0) {
                MSHookMessageEx(cls, sel, (IMP)DI15ScreenshotHookIMP, &orig);
            } else if (strncmp(enc, "v24@0:8@?16", 11) == 0) {
                MSHookMessageEx(cls, sel, (IMP)DI15ShotWithCompletionHook, &orig);
            } else {
                DI15Log(@"跳过 %@ %@ 编码=%s", name, selectorName, enc);
                continue;
            }

            if (orig) {
                gDI15ShotOrigIMPs[selectorName] = [NSValue valueWithPointer:orig];
                hooked++;
                DI15Log(@"挂 %@ %@", name, selectorName);
            }
        }
        if (methods) free(methods);
    }
    if (classes) free(classes);

    DI15Log(@"截图 hook 完成，共 %ld 个", (long)hooked);
}

// 统一的方向处理：更新横屏状态、判断刘海在哪侧、重排
static void DI15HandleOrientationChange(void) {
    if (!gDI15Window) return;

    BOOL landscape = DI15IsLandscapeNow();
    UIDeviceOrientation dev = gDI15LastDeviceOrientation;
    // LandscapeLeft = 设备向左转，刘海在左侧
    gDI15NotchOnLeft = (dev == UIDeviceOrientationLandscapeLeft);
    gDI15IsLandscape = landscape;

    CGRect active = DI15ActiveBounds();
    if (!CGSizeEqualToSize(gDI15Window.frame.size, active.size)) {
        gDI15Window.frame = active;
        DI15Log(@"窗口尺寸校正 -> %.0fx%.0f", active.size.width, active.size.height);
    }

    DI15Log(@"方向 dev=%ld 横屏=%d 刘海在%@ active=%.0fx%.0f window=%.0fx%.0f",
            (long)dev, (int)landscape,
            gDI15NotchOnLeft ? @"左" : @"右",
            active.size.width, active.size.height,
            gDI15Window.bounds.size.width, gDI15Window.bounds.size.height);

    DI15ApplyVisibility();
    DI15Relayout(NO);
}

static void DI15OrientationChanged(CFNotificationCenterRef center,
                                   void *observer,
                                   CFNotificationName name,
                                   const void *object,
                                   CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        DI15HandleOrientationChange();
    });
}

#pragma mark - 初始化

static void DI15SetupUI(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ DI15SetupUI(); });
        return;
    }
    if (gDI15Window || gDI15DidSetup) return;

    if (!NSClassFromString(@"UIWindow")) {
        DI15Log(@"UIWindow 不存在，放弃");
        return;
    }

    DI15LoadGeometryPrefs();
    CGRect screen = [UIScreen mainScreen].bounds;
    DI15Log(@"setup screen=%.0fx%.0f 岛宽=%.0f 高=%.0f top=%.0f",
            screen.size.width, screen.size.height,
            gDI15IslandWidth, gDI15IslandHeight, gDI15IslandTop);

    DI15Window *win = [[DI15Window alloc] initWithFrame:screen];
    win.windowLevel = UIWindowLevelStatusBar + 1;
    win.backgroundColor = [UIColor clearColor];
    win.opaque = NO;

    UIViewController *rootVC = [[UIViewController alloc] init];
    rootVC.view.backgroundColor = [UIColor clearColor];
    // 必须 YES：祖先 userInteractionEnabled=NO 会让挂在子视图上的手势识别器
    // 收不到触摸（表现就是「只有点到图标那块才响应」）。穿透由本 window 的
    // hitTest 负责，超出胶囊范围直接返回 nil，不会挡到下面的 App。
    rootVC.view.userInteractionEnabled = YES;
    win.rootViewController = rootVC;

    DI15CapsuleView *capsule = [[DI15CapsuleView alloc] initWithFrame:CGRectZero];
    capsule.state = DI15StateCollapsed;
    [rootVC.view addSubview:capsule];

    win.capsule = capsule;
    win.hidden = NO;

    gDI15Window = win;
    gDI15Capsule = capsule;
    gDI15DidSetup = YES;
    gDI15LastEnabled = 1;

    // 建立后立刻按真实方向校正一次
    DI15HandleOrientationChange();

    DI15Log(@"window 建立 scene=%@ capsule=%@",
            win.windowScene ? NSStringFromClass([win.windowScene class]) : @"nil",
            NSStringFromCGRect(capsule.frame));

    __block NSInteger tick = 0;
    if (!gDI15Ticker) {
        gDI15Ticker = [NSTimer timerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
            tick++;
            DI15CheckPrefsChanged();
            DI15SyncOrientationIfNeeded();
            DI15ApplyVisibility();
            if (gDI15Capsule) [gDI15Capsule updateClockIfIdle];
            if (tick % 5 == 0) DI15RequestNowPlaying();
        }];
        [[NSRunLoop mainRunLoop] addTimer:gDI15Ticker forMode:NSRunLoopCommonModes];
    }

    if (gDI15RegisterNowPlaying) {
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                        NULL,
                                        DI15MediaChangedCallback,
                                        CFSTR("kMRMediaRemoteNowPlayingInfoDidChangeNotification"),
                                        NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
    }

    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                    NULL,
                                    DI15OrientationChanged,
                                    CFSTR("com.apple.springboard.orientationchanged"),
                                    NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);

    [[NSNotificationCenter defaultCenter] addObserverForName:UIDeviceOrientationDidChangeNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(__unused NSNotification *note) {
        // 设备方向通知比界面方向早，等一下再读方向
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            DI15HandleOrientationChange();
        });
    }];

    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidChangeStatusBarOrientationNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(__unused NSNotification *note) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            DI15HandleOrientationChange();
        });
    }];

    DI15RequestNowPlaying();
    DI15Log(@"setup 完成");
}

static void DI15Bootstrap(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        DI15Log(@"========== DynamicIsland15 0.6.5 载入 ==========");
        DI15LoadMediaRemote();

        if (!DI15PrefBool(@"enabled", YES)) {
            DI15Log(@"enabled=0，不启动");
            return;
        }

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            DI15SetupUI();
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (!gDI15Window) DI15SetupUI();
        });
        // 通知 hook 晚于 UI 建立，失败不影响岛本身
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(25.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            @try {
                DI15InstallNotificationHooks();
            } @catch (NSException *exception) {
                DI15Log(@"安装通知 hook 异常: %@", exception);
            }
        });
        // 截图器 hook 更晚一点，确保 SpringBoard 完全就绪
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(30.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            @try {
                DI15InstallScreenshotHooks();
            } @catch (NSException *exception) {
                DI15Log(@"安装截图 hook 异常: %@", exception);
            }
        });
    });
}

__attribute__((constructor))
static void DI15Constructor(void) {
    @autoreleasepool {
        DI15Bootstrap();
    }
}
