# DynamicIsland15

iOS 15 上的灵动岛模拟插件，SpringBoard 独立窗口实现，不依赖任何 Android/越狱框架的 UI 轮子。

在 iPhone 13 Pro Max / iOS 15.5 / roothide + Dopamine 上开发并实测。

---

## 安装

**依赖**：`mobilesubstrate`（或 ellekit）、`preferenceloader`

**方式一：Sileo / Filza 装 deb**

```
com.jdev.dynamicisland15_<版本>-roothide_iphoneos-arm64e.deb
```

Release 页（tag `latest`）下载：

```
https://github.com/mycolor401/DynamicIsland15/releases/download/latest/com.jdev.dynamicisland15_0.5.6-roothide_iphoneos-arm64e.deb
```

装完重启 SpringBoard（或等 30 秒让所有 hook 挂完）。

**卸载**：Sileo 搜 `DynamicIsland15` 卸载。安全模式下插件不加载，进 Sileo 卸即可。

---

## 装了会看到什么

屏幕顶部刘海位置出现一条黑色胶囊，刚好包住刘海。

| 操作 | 效果 |
|---|---|
| 单击胶囊 | 展开成卡片（时间 / 正在播放的歌 / 最新通知） |
| 再次单击 | 收起 |
| 长按胶囊 | 进入校准模式：单击宽度 +3，双击高度 +2，再长按保存 |
| 有通知进来 | 原生横幅被收走，岛上展开显示标题 + 内容 + App 图标，5 秒后自动收起 |
| 展开有媒体时 | 右侧三个按钮：上一首 / 播放暂停 / 下一首 |

---

## 设置项

设置 → 灵动岛。

所有数值项 **点那一行直接弹窗输入**，保存后约 1 秒生效，不用重启桌面。

| 项 | 键名 | 默认 | 范围 | 说明 |
|---|---|---|---|---|
| 启用灵动岛 | `enabled` | 开 | — | 关掉立即消失 |
| 宽度（pt） | `islandWidth` | 160 | 120–320 | 刚好包住 13PM 刘海，比刘海窄会整条被遮住 |
| 高度（pt） | `islandHeight` | 36.5 | 28–72 | 底部露出量，36.5 约露出 3pt |
| 顶部偏移（pt） | `islandTop` | -3 | -20–12 | 负值往上出屏，视觉上从顶部“长”出来 |
| 展开卡片位置 | `islandExpandedTop` | 20 | -20–160 | 点开后卡片从哪开始往下铺 |
| 通知走灵动岛 | `notifyEnabled` | 开 | — | 关掉恢复系统原生横幅 |
| 停留时长（秒） | `notificationDuration` | 5 | 1–30 | 通知在岛上停留多久 |
| 录屏时隐藏岛 | `hideWhenCaptured` | 开 | — | `UIScreen isCaptured` |
| 截图时隐藏岛 | `hideWhenScreenshot` | 开 | — | hook 截图方法，拍完自动恢复 |

命令行等价操作：

```sh
defaults write com.jdev.dynamicisland15 islandWidth -float 160
defaults write com.jdev.dynamicisland15 hideWhenScreenshot -bool NO
```

> roothide 下 Settings 会缓存 prefs bundle，装完如果还是旧页面：杀掉「设置」重开，或重启 SpringBoard。

---

## 日志与排错

```sh
defaults read com.jdev.dynamicisland15.diag log | tail -40
defaults read com.jdev.dynamicisland15.diag last
```

启动正常时应该看到：

```
========== DynamicIsland15 x.x.x 载入 ==========
MediaRemote dlopen 失败: ...        ← 只有拿不到媒体时才出现，不影响岛
gGI15 setup screen=428x926 宽=160 高=36.5 top=-3.0
window 建立 scene=SBWindowScene capsule={{134, -3.0}, {160, 36.5}}
setup 完成
isCaptured 接口 可用
通知 hook 已挂载
扫描 NNNN 个类找截图入口
挂 xxx yyy
截图 hook 完成，共 N 个
```

截图时应该额外出现：

```
截图入口触发(无参/block) zzz
截图：隐藏岛
```

---

## 已知限制

1. **刘海宽度是物理上限**。13PM 的刘海是连续实体黑块（约 160pt 宽），岛的宽度被它锁死，只能“包住刘海”，不可能像真机那样在挖孔之间显示内容。
2. **没有 Live Activity**。ActivityKit 是 iOS 16.1+ 的框架，15.5 上不存在，所以外卖进度、球赛比分、导航这类真灵动岛内容拿不到；能读的只有 MediaRemote（正在播放）和通知。
3. **通知行为与真机相反**。真机灵动岛不接管普通通知（还是横幅），我们是把横幅收进岛里。视觉像，语义不同：原生横幅被隐藏后要看历史还得下拉通知中心。
4. **单卡**。真机长按可展开多张活动卡片并切换，这里长按是校准模式，只有一张卡。
5. **无触觉反馈**。
6. **截图隐藏依赖 hook**。系统不对普通截图发任何通知，只能 hook 截图方法并在抓帧前把窗口隐藏 60ms。如果某天系统改了截图实现，这一项会失效（日志里会没有“截图入口触发”）。

---

## 技术实现

### 窗口

SpringBoard 里自建 `UIWindow`，`windowLevel = UIWindowLevelStatusBar + 1`，全屏透明，重写 `hitTest` 只让胶囊区域吃事件：

```objc
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || self.alpha < 0.01 || !self.capsule) return nil;
    CGPoint local = [self.capsule convertPoint:point fromView:self];
    if (CGRectContainsPoint(self.capsule.bounds, local)) {
        return [self.capsule hitTest:local withEvent:event];
    }
    return nil;
}
```

### 启动时序

```
constructor  → 只登记，不做任何 UI
  +3s   → 建窗口（主队列）
  +20s  → 兜底重建（若第一次失败）
  +25s  → 挂通知 hook
  +30s  → 挂截图 hook
```

全链路 `dispatch_once`，重复调用安全。

### 通知接管

只 hook 一个方法，挂之前校验：

```objc
Class cls = objc_getClass("NCNotificationShortLookViewController");
const char *enc = method_getTypeEncoding(class_getInstanceMethod(cls, @selector(viewWillAppear:)));
// 只接受 v20@0:8B16 / v20@0:8c16
```

签名不符就跳过并写日志，不硬挂。命中后隐藏该 VC 自己的视图（不碰 SpringBoard 的 banner 容器），把 title/message/App 图标搬到岛上。

App 图标走 UIKit 私有接口：

```objc
_applicationIconImageForBundleIdentifier:format:scale:  →  (bundleID, 2, 3.0)
```

### 截图隐藏

iOS 15 上没有 `SBScreenShotter`；`SBScreenshotManager` 虽然有 `saveScreenshots` / `saveScreenshotsWithCompletion:`，但实际截图根本不调它们（挂上了但一条都不触发）。

正确做法是全局扫描：

```objc
Class *classes = objc_copyClassList(&count);
// 类名含 Screen / Shot，方法名含 screenshot
// 只挂两种安全签名：v16@0:8（无参 void）、v24@0:8@?16（单 block）
```

命中后 `hidden = YES` + `CATransaction flush`，**等 60ms** 再调原方法抓帧，1.5 秒后恢复。

### 设置页

`PSTextFieldCell` 在 iOS 15 的 Preferences 里读不出 `real` 类型值（显示空白、点不动），所以根 plist 的声明式配置全部废弃，改成代码构建 specifier：

```objc
spec.buttonAction = @selector(editNumber:);
// 点行 → UIAlertController 输入 → 写 CFPreferences → reloadSpecifiers
```

SpringBoard 侧每秒 `CFPreferencesAppSynchronize` 读一次，值变了才重排，不用 IPC。

---

## 构建

无本地构建链，全部走 GitHub Actions（`.github/workflows/build.yml`）：

1. macos-latest 装 Theos + iPhoneOS SDK
2. python 现场生成设置页图标（29/58/87）
3. `make package THEOS_PACKAGE_SCHEME=rootless`
4. `dpkg-deb -R` 拆包 → 去 `/var/jb` 前缀 → 改 `Architecture: iphoneos-arm64e` → 重打包成 roothide 布局
5. 发布到 tag `latest`，旧版本资产自动清理

构建失败时 build.log 的 head/tail 会进 tag `debug` 的 Release。

---

## 文件

```
Makefile                    THEOS 指向、SUBPROJECTS = prefs
control                     包信息（Depends: mobilesubstrate, preferenceloader）
Tweak.x                     全部逻辑（窗口 / 胶囊 / 媒体 / 通知 hook / 截图 hook）
DynamicIsland15.plist       Filter: com.apple.springboard
prefs/Makefile              设置 bundle
prefs/DI15RootListController.m  设置页（代码构建 specifier）
prefs/entry.plist           PreferenceLoader 入口
.github/workflows/build.yml CI
```

---

## 版本

- `0.5.6` 截图/录屏隐藏拆成两个独立开关
- `0.5.5` 截图隐藏改为全局扫描截图方法（修复 0.5.4 挂了但不触发）
- `0.5.4` 尝试 hook `SBScreenshotManager`
- `0.5.3` 首次尝试截图隐藏
- `0.5.2` 设置页改代码构建，点行弹窗输入
- `0.5.1` 设置项改 PSTextFieldCell（后发现 iOS 15 读不出 real）
- `0.5.0` 媒体控制三键、录屏隐藏、动画调硬（0.30s / damping 0.85）
- `0.4.1` 设置项加标题、展开卡片位置可调、恢复默认按钮
- `0.4.0` 动画重做（内容延迟淡入、先淡出再回缩）
- `0.3.0` 设置面板接入、prefs 秒级热更新、通知带 App 图标
- `0.2.0` 尺寸参数化 + 长按校准 + 通知接管 + 方向自适应
- `0.1.0` 首个可装版本：纯 UIKit 窗口 + 静态胶囊
