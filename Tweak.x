// ============================================================
// DynamicIsland15 0.1.0
// 目标进程 : SpringBoard (com.apple.springboard)
// hook     : 无。不使用 Logos %hook，不调用任何 SpringBoard 私有类，
//            只用自己的 UIWindow + UIKit 公共 API
// 进入时机 : __attribute__((constructor)) 仅做登记；真正初始化在
//            dispatch_after(3s, 主队列) 内完成，失败后 20s 再兜底一次，
//            dispatch_once 保证只初始化一次
// 日志     : NSLog + CFPreferences 域 com.jdev.dynamicisland15.diag
// ============================================================
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <stdarg.h>

static NSString *const kDI15PrefsDomain = @"com.jdev.dynamicisland15";
static NSString *const kDI15DiagDomain  = @"com.jdev.dynamicisland15.diag";
static const NSInteger kDI15MaxLogLines = 100;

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
        [store addObject:[NSString stringWithFormat:@"%.3f %@", CFAbsoluteTimeGetCurrent(), msg]];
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

#pragma mark - MediaRemote (dlopen，失败则静默降级)

typedef void (^DI15NowPlayingHandler)(CFDictionaryRef information);
typedef void (*DI15GetNowPlayingInfoFn)(dispatch_queue_t queue, DI15NowPlayingHandler handler);
typedef void (*DI15RegisterNowPlayingFn)(dispatch_queue_t queue);
typedef Boolean (*DI15SendCommandFn)(unsigned int command, id userInfo);

static void *gDI15MRHandle = NULL;
static DI15GetNowPlayingInfoFn gDI15GetNowPlayingInfo = NULL;
static DI15RegisterNowPlayingFn gDI15RegisterNowPlaying = NULL;
static DI15SendCommandFn gDI15SendCommand = NULL;

// MediaRemote 的 kMRMediaRemoteNowPlayingInfo* 是 CFStringRef 变量，不是字符串字面量，
// 必须 dlsym 取地址再解引用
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
    DI15Log(@"MediaRemote 载入 get=%p reg=%p cmd=%p", gDI15GetNowPlayingInfo,
            gDI15RegisterNowPlaying, gDI15SendCommand);
}

#pragma mark - 胶囊视图

typedef NS_ENUM(NSInteger, DI15State) {
    DI15StateCollapsed = 0,
    DI15StateExpanded  = 1,
};

@class DI15CapsuleView;

@interface DI15CapsuleView : UIView
@property (nonatomic, assign) DI15State state;
@property (nonatomic, copy) NSString *nowPlayingTitle;
@property (nonatomic, copy) NSString *nowPlayingArtist;
@property (nonatomic, strong) UIImage *nowPlayingArtwork;
- (void)updateClock;
- (CGRect)frameForState:(DI15State)state;
- (void)expandAnimated;
- (void)collapseAnimated;
@end

@interface DI15CapsuleView ()
- (void)setExpandedContentVisible:(BOOL)visible;
- (void)handleTap:(UITapGestureRecognizer *)gesture;
- (void)scheduleAutoCollapse;
@end

@implementation DI15CapsuleView {
    UIView *_artworkWrap;
    UIImageView *_artworkView;
    UILabel *_titleLabel;
    UILabel *_subtitleLabel;
    UILabel *_idleLabel;
    NSTimer *_collapseTimer;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor blackColor];
        self.layer.cornerRadius = 23.0;
        self.layer.masksToBounds = YES;
        self.userInteractionEnabled = YES;
        self.accessibilityLabel = @"DynamicIsland15";

        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                             action:@selector(handleTap:)];
        [self addGestureRecognizer:tap];

        _artworkWrap = [[UIView alloc] initWithFrame:CGRectZero];
        _artworkWrap.backgroundColor = [UIColor colorWithWhite:0.16 alpha:1.0];
        _artworkWrap.layer.masksToBounds = YES;
        _artworkWrap.userInteractionEnabled = NO;
        [self addSubview:_artworkWrap];

        _artworkView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _artworkView.contentMode = UIViewContentModeScaleAspectFill;
        _artworkView.userInteractionEnabled = NO;
        [_artworkWrap addSubview:_artworkView];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.textColor = [UIColor whiteColor];
        _titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.userInteractionEnabled = NO;
        [self addSubview:_titleLabel];

        _subtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _subtitleLabel.textColor = [UIColor colorWithWhite:0.65 alpha:1.0];
        _subtitleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightRegular];
        _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _subtitleLabel.userInteractionEnabled = NO;
        [self addSubview:_subtitleLabel];

        _idleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _idleLabel.textColor = [UIColor colorWithWhite:0.85 alpha:1.0];
        _idleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
        _idleLabel.textAlignment = NSTextAlignmentCenter;
        _idleLabel.userInteractionEnabled = NO;
        [self addSubview:_idleLabel];

        [self setExpandedContentVisible:NO];
        [self updateClock];
    }
    return self;
}

- (void)setExpandedContentVisible:(BOOL)visible {
    _artworkWrap.alpha = visible ? 1.0 : 0.0;
    _titleLabel.alpha = visible ? 1.0 : 0.0;
    _subtitleLabel.alpha = visible ? 1.0 : 0.0;
    _idleLabel.alpha = visible ? 1.0 : 0.0;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;

    if (self.state == DI15StateExpanded) {
        self.layer.cornerRadius = 32.0;
        CGFloat side = 56.0;
        _artworkWrap.frame = CGRectMake(18.0, (h - side) / 2.0, side, side);
        _artworkWrap.layer.cornerRadius = 14.0;
        _artworkView.frame = _artworkWrap.bounds;

        CGFloat textX = 18.0 + side + 14.0;
        CGFloat textW = w - textX - 18.0;
        _titleLabel.frame = CGRectMake(textX, h / 2.0 - 17.0, textW, 20.0);
        _subtitleLabel.frame = CGRectMake(textX, h / 2.0 + 3.0, textW, 16.0);
        _idleLabel.frame = CGRectMake(18.0, 0.0, w - 36.0, h);
    } else {
        self.layer.cornerRadius = h / 2.0;
        _artworkWrap.frame = CGRectZero;
        _titleLabel.frame = CGRectZero;
        _subtitleLabel.frame = CGRectZero;
        _idleLabel.frame = CGRectZero;
    }
}

- (void)updateClock {
    if (self.nowPlayingTitle.length > 0) return;
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateFormat = @"HH:mm";
    _idleLabel.text = [fmt stringFromDate:[NSDate date]];
}

- (void)handleTap:(UITapGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateRecognized) return;
    if (self.state == DI15StateCollapsed) {
        [self expandAnimated];
    } else {
        [self collapseAnimated];
    }
}

- (CGRect)frameForState:(DI15State)state {
    CGSize screen = [UIScreen mainScreen].bounds.size;
    if (state == DI15StateExpanded) {
        CGFloat w = MIN(340.0, screen.width - 32.0);
        CGFloat h = 104.0;
        return CGRectMake(floor((screen.width - w) / 2.0), 22.0, w, h);
    }
    CGFloat w = floor(screen.width * 0.52);
    CGFloat h = 46.0;
    // y = -8：顶部两角超出屏幕，视觉上从状态栏顶部生长出来，正好包住刘海
    return CGRectMake(floor((screen.width - w) / 2.0), -8.0, w, h);
}

- (void)expandAnimated {
    [_collapseTimer invalidate];
    _collapseTimer = nil;
    self.state = DI15StateExpanded;
    [self setExpandedContentVisible:YES];
    [self updateClock];
    CGRect target = [self frameForState:DI15StateExpanded];
    [UIView animateWithDuration:0.38
                          delay:0.0
         usingSpringWithDamping:0.82
          initialSpringVelocity:0.6
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self.frame = target;
        [self layoutIfNeeded];
    } completion:nil];
    [self scheduleAutoCollapse];
}

- (void)collapseAnimated {
    [_collapseTimer invalidate];
    _collapseTimer = nil;
    self.state = DI15StateCollapsed;
    CGRect target = [self frameForState:DI15StateCollapsed];
    [UIView animateWithDuration:0.38
                          delay:0.0
         usingSpringWithDamping:0.9
          initialSpringVelocity:0.5
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self.frame = target;
        [self layoutIfNeeded];
    } completion:^(BOOL finished) {
        [self setExpandedContentVisible:NO];
    }];
}

- (void)scheduleAutoCollapse {
    [_collapseTimer invalidate];
    __weak DI15CapsuleView *weakSelf = self;
    _collapseTimer = [NSTimer scheduledTimerWithTimeInterval:8.0
                                                     repeats:NO
                                                       block:^(NSTimer *timer) {
        DI15CapsuleView *strongSelf = weakSelf;
        if (strongSelf && strongSelf.state == DI15StateExpanded) {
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

// 只有点在胶囊上才接收触摸，其他区域全部穿透给 SpringBoard
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || self.alpha < 0.01 || !self.capsule) return nil;
    CGPoint local = [self.capsule convertPoint:point fromView:self];
    if (CGRectContainsPoint(self.capsule.bounds, local)) {
        return [self.capsule hitTest:local withEvent:event];
    }
    return nil;
}

@end

static DI15Window *gDI15Window = nil;
static DI15CapsuleView *gDI15Capsule = nil;
static NSTimer *gDI15Ticker = nil;
static BOOL gDI15DidSetup = NO;

#pragma mark - 媒体信息刷新

static void DI15ApplyNowPlaying(NSString *title, NSString *artist, UIImage *artwork) {
    if (!gDI15Capsule) return;
    gDI15Capsule.nowPlayingTitle = title;
    gDI15Capsule.nowPlayingArtist = artist;
    gDI15Capsule.nowPlayingArtwork = artwork;
    gDI15Capsule.accessibilityValue = title;
}

static UIImage *DI15ImageFromArtworkData(NSData *data) {
    if (![data isKindOfClass:[NSData class]] || data.length == 0) return nil;
    return [UIImage imageWithData:data];
}

static void DI15RequestNowPlaying(void) {
    if (!gDI15GetNowPlayingInfo) return;

    gDI15GetNowPlayingInfo(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(CFDictionaryRef information) {
        if (!information) {
            dispatch_async(dispatch_get_main_queue(), ^{
                DI15ApplyNowPlaying(nil, nil, nil);
            });
            return;
        }
        NSDictionary *info = (__bridge NSDictionary *)information;
        CFStringRef kTitle = DI15MRKey("kMRMediaRemoteNowPlayingInfoTitle");
        CFStringRef kArtist = DI15MRKey("kMRMediaRemoteNowPlayingInfoArtist");
        CFStringRef kArtwork = DI15MRKey("kMRMediaRemoteNowPlayingInfoArtworkData");

        NSString *title = nil;
        NSString *artist = nil;
        NSData *artworkData = nil;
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

        dispatch_async(dispatch_get_main_queue(), ^{
            DI15ApplyNowPlaying(title, artist, DI15ImageFromArtworkData(artworkData));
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

#pragma mark - 初始化

static void DI15SetupUI(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            DI15SetupUI();
        });
        return;
    }
    if (gDI15Window || gDI15DidSetup) return;

    Class windowClass = NSClassFromString(@"UIWindow");
    if (!windowClass) {
        DI15Log(@"UIWindow 类不存在，放弃（非 SpringBoard 进程？）");
        return;
    }

    CGRect screen = [UIScreen mainScreen].bounds;
    DI15Log(@"setup 开始 screen=%.0fx%.0f", screen.size.width, screen.size.height);

    DI15Window *win = [[DI15Window alloc] initWithFrame:screen];
    win.windowLevel = UIWindowLevelStatusBar + 1;
    win.backgroundColor = [UIColor clearColor];
    win.opaque = NO;

    UIViewController *rootVC = [[UIViewController alloc] init];
    rootVC.view.backgroundColor = [UIColor clearColor];
    rootVC.view.userInteractionEnabled = NO;
    win.rootViewController = rootVC;

    DI15CapsuleView *capsule = [[DI15CapsuleView alloc] initWithFrame:CGRectZero];
    capsule.state = DI15StateCollapsed;
    capsule.frame = [capsule frameForState:DI15StateCollapsed];
    [rootVC.view addSubview:capsule];

    win.capsule = capsule;
    win.hidden = NO;

    gDI15Window = win;
    gDI15Capsule = capsule;
    gDI15DidSetup = YES;

    DI15Log(@"window 已建立 level=%.0f scene=%@ hidden=%d capsule=%@",
            win.windowLevel,
            win.windowScene ? NSStringFromClass([win.windowScene class]) : @"nil",
            (int)win.hidden,
            NSStringFromCGRect(capsule.frame));

    // 每 1 秒刷新时间；每 5 秒主动拉一次媒体信息（Darwin 通知不可靠时的兜底）
    __block NSInteger tick = 0;
    if (!gDI15Ticker) {
        gDI15Ticker = [NSTimer timerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
            tick++;
            if (gDI15Capsule) [gDI15Capsule updateClock];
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
        DI15Log(@"已注册播放信息变化通知");
    }

    DI15RequestNowPlaying();
    DI15Log(@"setup 完成");
}

static void DI15Bootstrap(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        DI15Log(@"========== DynamicIsland15 0.1.0 载入 ==========");
        DI15LoadMediaRemote();

        BOOL enabled = YES;
        CFStringRef v = CFPreferencesCopyAppValue(CFSTR("enabled"), (__bridge CFStringRef)kDI15PrefsDomain);
        if (v) {
            enabled = CFBooleanGetValue((CFBooleanRef)v);
            CFRelease(v);
        }
        DI15Log(@"enabled=%d", (int)enabled);
        if (!enabled) return;

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            DI15SetupUI();
        });
        // 兜底：3 秒那次如果因为进程尚未就绪而失败，20 秒再试一次
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (!gDI15Window) DI15SetupUI();
        });
    });
}

__attribute__((constructor))
static void DI15Constructor(void) {
    @autoreleasepool {
        DI15Bootstrap();
    }
}
