# DynamicIsland15

在 iOS 15 上模拟灵动岛的 SpringBoard 插件。开发测试环境：iPhone 13 Pro Max / iOS 15.5 / rootHide + Dopamine。

## 版本与下载

- **当前迭代版：0.7.2** — [latest Release](https://github.com/mycolor401/DynamicIsland15/releases/tag/latest)。加入转回竖屏后延迟 0.85 秒恢复显示的尝试；**横屏返回桌面残影尚未完成真机验证，不能当作已修复**。
- **独立恢复版：0.6.7** — [0.6.7 恢复版 Release](https://github.com/mycolor401/DynamicIsland15/releases/tag/restore-0.6.7)。首次构建完成后提供 rootless 与 roothide 两种包。恢复构建固定使用原始提交 `5b765629524665d985426798c4b67c2796b8190e`，不混入 0.7.x 代码、不覆盖 main 或 latest。
- [0.6.7 原始源码](https://github.com/mycolor401/DynamicIsland15/tree/5b765629524665d985426798c4b67c2796b8190e)。恢复包是重新编译的产物，不保证与当年的二进制逐字节相同。

**0.6.7 不是横屏修复版。** 该版本使用 scene 绑定与设备方向检测，已反馈横屏隐藏不生效、返回桌面时出现旋转残影。保留它是为了回退对比。

## 安装与回退

依赖：`mobilesubstrate`（越狱环境对应的注入实现）与 `preferenceloader`。

在 Sileo / Filza 中安装适合环境的 deb：

```text
rootHide:
com.jdev.dynamicisland15_<版本>-roothide_iphoneos-arm64e.deb

rootless:
com.jdev.dynamicisland15_<版本>_iphoneos-arm64.deb
```

安装更新不会让已运行的 SpringBoard 自动换用新 dylib。保存当前工作后，通过包管理器提供的方式重启 SpringBoard，再等待约 30 秒，让延迟挂载的 hook 就绪。仅等待 30 秒不能替代重启。

回退 0.6.7：下载独立恢复 Release 内的匹配包，使用包管理器的降级/安装本地包功能。若提示新版本已安装，选择明确的降级操作；不要直接删除插件文件或修改 dpkg 数据库。设置通常会保留，恢复默认按钮会重置插件配置；没有必要为回退先清空配置。

## 交互

| 操作 | 行为 |
|---|---|
| 无通知目标时单击胶囊 | 展开或收起卡片 |
| 点击通知卡片 | 尝试打开来源 App；不是执行原始通知的默认操作，不能保证进入具体聊天/消息页面 |
| 上滑展开卡片（0.6.7 起） | 收起为胶囊；下一条通知会重新展开 |
| 连续通知（0.6.7 起） | 已展开时更新内容与停留计时，不重复完整展开动画 |
| 媒体卡片按钮 | 上一首 / 播放暂停 / 下一首 |
| 长按胶囊 | 校准模式：单击加宽、双击增高、再次长按保存 |

上滑只隐藏展开卡片，不删除系统通知，也不把插件永久关闭。当前单卡实现会被后来的通知替换，没有队列或堆叠翻页。

## 设置

设置 → 灵动岛。数值项点击整行弹窗输入；保存后约 1 秒更新。开关由插件轮询读取。安装后设置页若未更新，退出并重新打开设置 App。

| 项目 | 键名 | 默认值 | 说明 |
|---|---|---|---|
| 启用灵动岛 | `enabled` | 开 | 关闭插件窗口；启动时关闭后可能需要重启 SpringBoard 才能重新建立 UI |
| 宽度 | `islandWidth` | 160 pt | 运行时限制 120–320 |
| 高度 | `islandHeight` | 36.5 pt | 运行时限制 28–72 |
| 顶部偏移 | `islandTop` | -3 pt | 负数向屏幕顶部移动 |
| 展开位置 | `islandExpandedTop` | 20 pt | 展开卡片的顶部位置 |
| 通知接管 | `notifyEnabled` | 开 | 隐藏原生横幅视图，在岛上显示通知 |
| 停留时长 | `notificationDuration` | 5 秒 | 运行时限制 1–30 秒 |
| 毛玻璃背景 | `useBlurBackground` | 关 | 开启使用 UIVisualEffectView；关闭纯黑；当前实现也影响收起背景 |
| 横屏不生效 | `hideInLandscape` | 开 | 目标行为为横屏隐藏、回竖屏恢复；**检测与残影仍有已知问题** |
| 录屏隐藏 | `hideWhenCaptured` | 开 | 每秒检查屏幕捕获状态 |
| 截图隐藏 | `hideWhenScreenshot` | 开 | hook 截图入口；依赖系统实现 |

13 Pro Max 的历史实测尺寸为宽 160、高约 36.5、top 约 -3；展开位置可以按需要调整，曾使用约 39.9。它们是可调配置，不代表所有设备都适用。

```sh
defaults read com.jdev.dynamicisland15
defaults write com.jdev.dynamicisland15 islandWidth -float 160
```

## 日志与验证

```sh
defaults read com.jdev.dynamicisland15.diag log | tail -40
defaults read com.jdev.dynamicisland15.diag last
```

0.6.7 起单独记录最近方向结果；0.6.8 起增加方向历史：

```sh
defaults read com.jdev.dynamicisland15.diag lastOrientation
defaults read com.jdev.dynamicisland15.diag orientationHistory
```

日志只保留有限行数，连续消息会冲掉启动记录。`orientationHistory` 在 0.6.7 中不存在，不要把缺少该键当作安装失败。检查启动版本、已安装版本与用户实际看到的画面；`hidden=1` 只能证明代码设置过隐藏，不能证明合成残影已消失。

日志可能包含通知标题、正文与 bundle ID，分享前应遮盖敏感消息。

## 已知问题与能力边界

1. **横屏返回桌面仍存在大块黑影/旋转残影反馈。** 多版尝试包括窗口尺寸校正、scene 绑定/回退、物理方向/加速度检测、隐藏时零尺寸与延迟恢复，尚未形成确认稳定的解决方案。
2. 加速度判断的是手机物理姿态，不等于前台 App 的界面方向。方向锁、平放、强制横屏视频、横持返回竖屏桌面等场景不能简单等同；历史日志不足以证明系统缩放了加速度数据。
3. 通知接管依赖私有类与方法；曾出现通知中心透明、原生横幅残影及点击死角，不能保证所有通知/插件组合无冲突。
4. 通知点击当前仅尝试打开 App，不保证深链、具体消息跳转或系统通知已读语义。
5. iOS 15 无 ActivityKit / Live Activity，不能接入外卖、球赛等 Live Activity 数据。
6. 刘海是物理遮挡，不能在实体黑块内部显示内容。这里只能模拟胶囊及展开卡片。
7. 截图隐藏依赖系统截图入口，录屏检测有轮询延迟；没有可靠的全系统截屏隐私保证。
8. 无多卡堆叠、无触觉反馈。与 iOS 原生灵动岛的通知语义不同。

## 实现与构建

目标进程：`com.apple.springboard`。UIKit 独立窗口与胶囊视图，重写 hitTest 实现区域外穿透；后期版本窗口层级为 `UIWindowLevelAlert + 10`。通知 hook 目标为 `NCNotificationShortLookViewController -viewWillAppear:` / `-viewWillDisappear:`，在启动约 25 秒后校验方法签名再挂载。

启动约 3 秒建立 UI、20 秒兜底、25 秒挂通知 hook、30 秒挂截图 hook。媒体通过动态加载 MediaRemote 获取；设置页使用 PSButtonCell 弹窗输入与 CFPreferences 保存。截图入口通过 runtime 扫描挂载。

手机不要求安装 Theos；GitHub Actions 在 macOS runner 编译：

```sh
make package FINALPACKAGE=1 \
  THEOS="$HOME/theos" \
  THEOS_PACKAGE_SCHEME=rootless \
  ARCHS="arm64 arm64e" \
  TARGET="iphone:clang:${SDKVER}:15.0"
```

rootless 包解开后去除布局中的 `/var/jb` 前缀，将 Architecture 改为 `iphoneos-arm64e`、Version 增加 `-roothide` 后重新打包。此流程沿用项目原有 CI，不等于对所有 rootHide 版本的通用兼容保证。

- `.github/workflows/build.yml`：main 迭代构建，发布 latest；日志发布 debug。latest 内旧资产可能被清理。
- `.github/workflows/restore-067.yml`：固定原始 0.6.7 提交，独立发布 `restore-0.6.7`；不清理 latest，不受 latest 资产清理影响。
- 恢复工作流严格检查编译结果；历史主工作流包含 continue-on-error，不能仅凭绿色 workflow 判断编译成功，应检查日志与包。

## 版本记录

| 版本 | 改动与状态 |
|---|---|
| 0.7.2 | 尝试转回竖屏后延迟 0.85 秒恢复，待真机验证 |
| 0.7.1 | 隐藏时将窗口设为 CGRectZero；用户仍反馈旋转残影 |
| 0.7.0 | 加速度方向判断改相对比较；已记录横屏检测及 hidden=1，但残影仍在 |
| 0.6.9 | 引入 CoreMotion 加速度检测；绝对阈值未触发 |
| 0.6.8 | 回退显式 scene 绑定，固定窗口尺寸，增加方向历史；仍反馈黑块 |
| 0.6.7 | 上滑收起、连续通知不重复完整展开；开启设备方向通知、尝试 scene 绑定；单独保留恢复版，横屏有问题 |
| 0.6.6 | 提升窗口层级、调整系统横幅容器交互；用户确认通知可点击 |
| 0.6.5 | 尝试物理方向检测及横幅残影压制 |
| 0.6.4 | 尝试 scene 坐标方向及祖先视图交互修正，横屏未解决 |
| 0.6.3 | 背景选择开关、整块点击与旋转校正尝试 |
| 0.6.1 | 横屏隐藏开关与打开来源 App；runtime 调用修链接失败 |
| 0.5.13 | 展开毛玻璃背景 |
| 0.5.12 | 排除通知中心/锁屏场景，尝试修通知透明 |
| 0.5.11 | 通知展示期间冻结媒体刷新，避免被顶成时间 |
| 0.5.10 | 修 block 变量赋值编译错误 |
| 0.5.8 | 点击延迟与后台偏好轮询优化尝试 |
| 0.5.7 | 展开卡片布局、时间重叠与占位封面调整 |
| 0.5.6 | 截图与录屏隐藏独立开关 |
| 0.5.5 | 截图入口改 runtime 扫描 |
| 0.5.2 | 设置页改代码构建与弹窗输入 |
| 0.5.0 | 媒体控制按钮及动画调整 |
| 0.4.0–0.4.1 | 尺寸与展开位置可调、设置项补充 |
| 0.3.0 | 设置面板、偏好轮询、App 图标 |
| 0.2.0 | 参数化、校准、通知接管 |
| 0.1.0 | 首个 UIKit 胶囊版本 |
