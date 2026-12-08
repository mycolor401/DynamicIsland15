# DynamicIsland15

iOS 15 灵动岛，SpringBoard 独立 UIWindow 实现。

- 目标进程：`com.apple.springboard`
- hook：**无**（不使用 Logos `%hook`，不调用任何 SpringBoard 私有类；只用 UIKit 公共 API）
- 进入时机：`__attribute__((constructor))` 登记 → `dispatch_after(3s)` 主队列初始化 → 20s 兜底
- 媒体信息：`dlopen` MediaRemote + `dlsym`，取不到就只显示时间，不影响启动
- 诊断日志：`CFPreferences` 域 `com.jdev.dynamicisland15.diag`

## 装完看日志

```sh
defaults read com.jdev.dynamicisland15.diag last
defaults read com.jdev.dynamicisland15.diag log
```
