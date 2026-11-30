# 本地补丁说明

本目录是 `flutter_overlay_window` 1.0.2 的内置副本(通过 `dependency_overrides`
生效),只为修复上游尚未处理的问题。除下列改动外与上游一致,升级上游时请优先
比对是否已修复,已修复则删除本目录并移除 override。

## 1. 旋转后悬浮窗边界仍按旧方向计算

- 现象:横屏时无法把悬浮窗拖到屏幕最左 / 最右(竖屏宽度成了右边界)。
- 原因:`OverlayService.szWindow` 只在 `onCreate` 读取一次。
- 修复:`refreshDisplayMetrics()` 按当前窗口度量刷新尺寸并失效系统栏缓存,
  在 `onConfigurationChanged` 与每次计算边界前调用。

## 2. 吸附行为无法运行时切换

- 需求:手机端「边缘吸附」需要做成开关。
- 修复:`OverlayService.setPositionGravity()` + 渠道方法 `setPositionGravity`,
  Dart 侧对应 `FlutterOverlayWindow.setPositionGravity()`。

## 3. 主界面调用 updateFlag 无效(触摸穿透开关)

- 现象:主界面点「触摸穿透」不生效,悬浮窗仍可拖动。
- 原因:Dart 侧用 `_overlayChannel`(x-slayer/overlay)发送,该通道只在悬浮窗
  服务(overlay 引擎)注册;主引擎没有该通道,调用被吞。
- 修复:Dart 侧改走主引擎通道,Activity 侧插件新增 `updateFlag` 转发到
  `OverlayService.setOverlayFlag()`。

## 4. 旋转后窗口可能落在屏幕外

- 修复:`onConfigurationChanged` 里按新边界重新夹取并回传位置。

## 5. 拖动结束后不回传位置

- 需求:悬浮窗需要记住上次位置。
- 修复:拖动结束与吸附动画结束时,经 overlay 消息通道回传
  `{type: 'overlay_position', x, y}`(逻辑像素)。

## 6. 主界面调用 resizeOverlay 无效

- 现象:在主界面调整背景板宽高时,Android 原生悬浮窗窗口大小始终停留在初始尺寸。
- 原因:Dart 侧 `resizeOverlay` 走 `_overlayChannel`(只在悬浮窗引擎注册),主界面调用抛 `MissingPluginException`。
- 修复:Dart 侧改走主引擎通道,Activity 侧插件转发给 `OverlayService.resizeOverlay()`(参数单位为逻辑 dp)。

## 7. 横屏/贴边边界过于保守

- 现象:横屏或竖屏下无法将悬浮窗拖到贴近顶部或底部的区域。
- 原因:`getSafeBoundaries()` 始终扣除状态栏与导航栏高度,且未关闭 `fitInsetsTypes` 与刘海区裁剪。
- 修复:`getSafeBoundaries()` 改为完整屏幕范围 `[0, 0, width, height]`,并设置 `LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS` 与 `setFitInsetsTypes(0)`,`inPortrait()` 改为基于最新 `szWindow` 尺寸判定。

## 8. 重复开关悬浮窗抛 `Stream has already been listened to`

- 现象:关闭后再打开悬浮窗,主界面开关状态停留在关闭且位置轮询/心率转发中断。
- 原因:`FlutterOverlayWindow._controller` 为单订阅 `StreamController`,二次 `listen` 抛 `StateError`。
- 修复:`_controller` 改为 `StreamController.broadcast()`。

## 9. 分方向记忆位置与横竖屏旋转比例映射

- 需求:记住竖屏与横屏各自拖放的位置;未在目标方向拖动过时旋转不挤坏原方向位置、并保持相对屏幕边缘比例。
- 修复:
  - `OverlayBounds.scalePosition` 在无目标方向历史坐标时按旧/新屏幕尺寸等比例映射;
  - `OverlayService` 分方向记录用户拖动位置,旋转时优先恢复目标方向已存位置;
  - `showOverlay` 支持透传 `altPosition`、`getCurrentPosition` 返回 `isLandscape` / `isUserPositioned`。
