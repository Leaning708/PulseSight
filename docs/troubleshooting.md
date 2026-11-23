# 排障手册

开发过程中实际踩过的坑与已验证的解法。遇到"看起来应该工作但不工作"的情况,先查这里。

## macOS / 桌面端

### 1. 悬浮窗黑底(透明失败)

三层全透明缺一不可,任何一层不透明都会露出黑底:

1. `window.isOpaque = false`(`setAsFrameless` 会强制 `true`,必须在其后重设)
2. FlutterView 图层 `layer?.isOpaque = false`
3. **`FlutterViewController.backgroundColor = .clear`**(Flutter 3.7+ 默认黑色,最隐蔽的元凶)

已实现于 `MainFlutterWindow.swift` 的 `OverlayWindowSupport`(通道 `pulsesight/overlay_window`)。
即便如此,Flutter 3.50 的 Skia 后端在 macOS 27 上**仍无法渲染出真正的透明窗口**(桌面端观察为黑底)——这是引擎层限制。Android 端无此问题。

**当前方案**:桌面悬浮窗为深色底板样式,底板颜色/透明度可调;纯透明需求待引擎支持后再启用(代码已保留:OverlayStyle 中相关逻辑)。

### 2. 整个应用从 Dock 消失 / 鼠标事件全部穿透

**`window_manager.setSkipTaskbar(true)` 在 macOS 上会把整个应用切成 `.accessory`**(`NSApplication.shared.setActivationPolicy(.accessory)`),而 `NSApplication` 是进程级单例(所有引擎共享),副窗口调用会波及主窗口:
- Dock 图标消失
- 主窗口收不到鼠标事件(悬浮窗的穿透开关开着的表象)

解法:macOS 上**永远不要调用** `setSkipTaskbar`(代码已在 `DesktopOverlayPage` 中按平台条件屏蔽);Windows 上无此问题。
误开后修复:`defaults delete com.pulsesight.pulseSight desktop_overlay.mouse_passthrough` 后重启(或用主界面开关重设)。

### 3. 主窗口关闭后找不回来

`applicationShouldTerminateAfterLastWindowClosed` 返回 true 时关窗即杀进程。本项目已改为:

- 关闭按钮 = 隐藏(`performClose → orderOut`)
- 点击 Dock 图标恢复(`applicationShouldHandleReopen`,**不能依赖 `hasVisibleWindows` 标志**——悬浮窗始终可见会污染该标志,须直接检查主窗口 `isVisible`)

### 4. xcodebuild 报 "Failed to load code for plug-in com.apple.dt.IDESimulatorFoundation"(Symbol not found)

**Command Line Tools 与 Xcode 大版本不匹配**(如 CLT 26.5 + Xcode 26.6)。CLT 安装的私有框架 shadow 了 Xcode 的。

```bash
sudo xcodebuild -runFirstLaunch        # 官方修复
softwareupdate --list && sudo softwareupdate -i -a   # 更新 CLT 到与 Xcode 一致
```

验证:`pkgutil --pkg-info=com.apple.pkg.CLTools_Executables` 的版本应与 Xcode 一致。

### 5. pod 命令崩溃(NoMethodError / VersionConflict)

Homebrew Ruby 升级后,旧 gem 安装的 CocoaPods 失效。

```bash
rm -f /opt/homebrew/lib/ruby/gems/<旧版本>/bin/pod   # 清掉抢占 PATH 的旧 shim
brew install cocoapods                               # 用 brew 重装
hash -r && which pod && pod --version
```

### 6. ColorPicker 报 "No Material widget found"

flutter_colorpicker 的 ColorPicker 内部含 `DropdownButton`(rgb/hsv/hsl 格式切换),其 `debugCheckHasMaterial` 用 **LookupBoundary 有界查找**。已用 `Material` 包裹 ColorPicker 修复;若仍出现,可 `labelTypes: const []` 移除该下拉(格式标签为装饰性)。

### 7. 合成鼠标事件(CGEvent)收不到 Flutter 内容响应

macOS 真机上,CGEvent 合成的点击/滚轮能到达**原生层**(标题栏、关闭按钮),但 Flutter 内容区可能不响应(原因未查明,与鼠标穿透状态有关:穿透开启时全部穿透)。解法:

- 删除穿透偏好 + 重启:`defaults delete com.pulsesight.pulseSight desktop_overlay.mouse_passthrough`
- 或用主界面开关关闭穿透后再驱动

Android 端无此问题(`adb shell input` 完整可用)。

### 8. PageDown 键盘滚动无效

Flutter ListView 未持有键盘焦点。测试环境请用 `adb`(Android)或 CGEvent 滚轮(macOS,注意小增量多次,单次大增量会被截断)。

### 9. Windows 悬浮窗随机闪退(26–200 秒内进程消失)

**根因在 Flutter 嵌入层,应用层无法修复。** Windows 上 `desktop_multi_window` 为悬浮窗另起一个完整引擎;Flutter 的 Windows 嵌入层(`flutter_windows.dll`)在**单进程多引擎**下创建第二个视图时会重置平台线程的 EGL current context,污染第一个引擎 raster 线程状态,之后任意一帧都可能野指针 → 进程级 `0xc0000005`。

上游已声明该用法不受支持:[flutter#138248](https://github.com/flutter/flutter/issues/138248)、[flutter#152299](https://github.com/flutter/flutter/issues/152299)。

判定依据(本项目实测):

1. 事件日志中崩溃签名固定:`pulse_sight.exe` + `flutter_windows.dll` + `0xc0000005` + 同一构建内同一偏移。
2. 只与"是否存在第二个引擎"相关:关闭悬浮窗时长时间存活;开启后约 33/51/100/134 秒崩溃(6 次运行,每次最多 200 秒采样)。
3. **把悬浮窗内容换成空白 `ColoredBox` 仍会崩溃** → 与业务 widget / ViewModel / 跨窗口通道无关。
4. 与帧率正相关:连接设备后心跳动画约 60fps,渲染帧数激增,故表现为"一连接就秒退"。

排查时不要被"补了某个 Dart 空指针"误导:同期还修掉了 `DesktopOverlayPage._handleMethodCall` 漏写 `break` 导致 `TypeError` 的缺陷,那只会让**悬浮窗不刷新**(停在灰心 `--`),不会杀进程。

**当前处置(方案 B):Windows 悬浮窗改为独立子进程**

- 主进程调 `WindowsOverlayProcessService`:绑定 `127.0.0.1:0` → 用同一个 exe
  以 `--overlay-process --overlay-port=<port>` 拉起子进程 → 子进程连回端口;
- 子进程(`OverlayProcessPage`)是**单引擎进程**,窗口/透明/置顶/穿透全部正常
  (macOS 的 `DesktopOverlayPage` 那套逻辑在 Windows 上本来就是对的,只是
  不能放在同进程);
- 状态走换行 JSON:`state`(bpm/status/style)、`passthrough`、`show`/`hide`、
  `quit`,以及子进程的 `ready`(就绪后主进程补发快照,避免丢帧);
- 子进程崩溃/退出与主进程无关;主进程退出或链路断开时子进程自行退出,
  主进程侧另有兜底强杀,避免残留窗口;
- 连续启动失败 3 次后熔断,不再反复拉起。

实测(1920×1200、125% 缩放):开启后进程数 2,悬浮窗窗口 `136×170`
位于 `(1768,1018)` 且 `WS_EX_TOPMOST`;关闭开关时不拉起子进程;
结束主进程 3 秒内子进程消失、无残留。

> ⚠️ 这是**临时方案**,目的是绕开引擎缺陷。官方 Desktop Windowing API 转正后
> 应按 [TODO.md](../TODO.md) 第 1 条改回"单引擎多视图",并删除子进程与 IPC 层。
> 在此之前**不要**把 Windows 改回同进程多引擎。

复现脚本(验证没有回归):

```powershell
flutter build windows --debug
# 先让悬浮窗开关处于开启状态,再启动
$p = Start-Process "build\windows\x64\runner\Debug\pulse_sight.exe" -PassThru
Start-Sleep 10
# 期望:两个 pulse_sight 进程(主进程 + 悬浮窗子进程)
Get-Process pulse_sight | Select-Object Id, MainWindowTitle
# 结束主进程后,子进程应在数秒内自动退出
Stop-Process -Id $p.Id -Force; Start-Sleep 3
Get-Process pulse_sight -ErrorAction SilentlyContinue   # 期望为空
```

回归判据:**进程数=2**、悬浮窗窗口 `WS_EX_TOPMOST` 且位于工作区右下角、
主进程退出后无残留子进程;而不是像旧方案那样"看能不能撑过 200 秒"。

### 10. Windows 顶栏 ❤ 图标抽风(被挤成竖条并移位)

**症状**:

- 切到「显示端」页后,顶栏左上角的心形图标消失,同时在别处出现一条被横向挤压、
  纵向拉长的红色心形竖条(≈15×310px,品牌红约 50% 不透明度);切回其他页恢复。
- 鼠标移入/移出**带 `tooltip` 的按钮**(如右上角主题切换)时,同一竖条会闪现一瞬。

**根因**:上述两处都会产生 **saveLayer 合成图层** —— 前者是禁用行的
`Opacity(0.5)`,后者是 `Tooltip` 的 `FadeTransition`(150ms 淡入 / 75ms 淡出,
框架内硬编码)。**Windows 的 Impeller 后端在帧内存在 saveLayer 时,会把其它
文字/图标字形以错误变换光栅化**(实测顶栏 ❤ 被约 `scale(0.68, 14)` 画到别处,
并继承该图层的 alpha)。与 ❤ 本身无关,任何字形都可能被波及。

**判定依据**:

1. 只有含禁用行的「显示端」页静态复现;切到「模拟场景」正常;
2. 把禁用行改成"按颜色 alpha 变暗"(不建图层)后该页恢复;
3. **A/B 对照**:同一份 Dart 代码,人为加回 `Opacity(0.55)` 后——
   Impeller 下必现竖条并丢失 ❤,**Skia 下完全正常**(截图对比)。
   说明这是 Impeller(Windows)的后端缺陷,而非布局/绘制代码问题。

**最终解法(两层)**:

1. **渲染后端**:`windows/runner/main.cpp` 设置
   `project.set_impeller_switch(flutter::ImpellerSwitch::Disabled)`,Windows 与
   macOS 统一走 Skia。这样所有 saveLayer 场景(tooltip 淡入淡出、dialog/menu
   路由过渡、`AnimatedOpacity`、SnackBar 等)一并免疫。
   ⚠️ 改的是 runner C++,**必须重新构建**(`flutter run -d windows`),
   热重载无效;也**不要**再用 `--enable-impeller` 启动,否则缺陷复现。
2. **代码层**:`SettingRow` 的禁用态改为颜色 alpha 衰减,不再建图层
   (`test/ui/core/widgets/setting_row_test.dart` 断言禁用行内内容没有
   `Opacity` 祖先),作为后端再变化时的防御。

> 经验:Windows 上出现"莫名字形错位/竖条/残影"时,先检查该帧有没有
> `Opacity` / `AnimatedOpacity` / `FadeTransition` / 带 `tooltip` 的控件。
> 另外注意 `windows/runner/*.cpp` **只能写 ASCII**:MSVC 在代码页 936 下把
> C4819(含非当前代码页字符)当作错误,中文注释会直接编译失败。


## 蓝牙心率设备(BLE)

### 搜不到手环 / 「未发现设备」

1. 手环端确认 **设置 → 心率广播** 已开启(部分型号在运动模式中开启);
   小米手环在被连接并断开后,可能不再广播设备名与 0x180D 标记,这是固件行为。
   应用会记住上次设备并以「上次连接」显示在列表顶部,直接点击即可重连,
   不需要重新开关手环广播;
2. 手环同一时间只能被一个中心设备连接:先在手机 App 端断开,或在手环上关闭再重新开启心率广播;
3. 打开设备弹窗里的「显示全部蓝牙设备」,确认手环是否出现在列表(未声明 0x180D 的固件只会出现在全部设备中);
4. macOS 检查蓝牙已开启、应用有蓝牙权限;Android 11 及以下还需打开系统定位服务;
5. Android 连续扫描有频率限制(30 秒内最多 5 次),频繁点「重新扫描」会失败,等半分钟再试。

### 连接失败:未找到心率测量服务(0x2A37)

设备没有对外提供标准心率服务。确认开启的是「心率广播」而不是「心率监测」;
少数型号只广播厂商私有数据、不开放标准 GATT,此类设备需要厂商协议适配,
本应用的通用实现无法读取。

### macOS 首次连接没有弹权限框 / 状态一直是未连接

App Sandbox 必须包含 `com.apple.security.device.bluetooth`(已配置在
`macos/Runner/*.entitlements`),`Info.plist` 需要 `NSBluetoothAlwaysUsageDescription`。
若曾误点拒绝,到「系统设置 → 隐私与安全性 → 蓝牙」重新勾选 PulseSight,然后重启应用。

### 连接后心率偶尔归零 / 断线

- 手环未佩戴或佩戴过松时可能上报 0,数据源已过滤 0 与异常大值;
- 走出蓝牙范围会触发自动重连(1s / 2s / 4s 三次),全部失败后主界面显示错误;
- macOS 的 BLE 在长时间挂起后可能进入异常状态,关闭再打开系统蓝牙可恢复。

### 模拟模式没有低 / 中 / 高选项

三档场景只在**模拟模式**下显示,位置在连接按钮下方(不再单独占一个导航页)。
默认是真实设备模式:点击「连接设备」,在弹窗底部选择「使用模拟数据」;
或首次启动时使用 `flutter run -d macos --dart-define=PULSESIGHT_SIMULATE_HEART_RATE=true`。

## Android 端

### 1. 悬浮窗空白(引擎启动失败)

logcat 关键字:`Could not resolve main entrypoint function`。
原因:flutter_overlay_window 的 `DartEntrypoint("overlayMain")` 只在**根库(main.dart)中解析入口函数** — overlayMain 定义在独立文件且未被 main.dart 引用时解析失败。
解法:overlayMain 必须定义在 main.dart(已修复,含注释说明)。

### 2. 悬浮窗尺寸错误(内容溢出)

`FlutterOverlayWindow.showOverlay(height/width)` 的单位是**物理像素**,不是逻辑像素。需按 `devicePixelRatio` 换算(见 `AndroidDisplayService.showOverlay`)。

### 3. 悬浮窗偶发空白(零尺寸竞态)

主应用切后台瞬间启动悬浮窗服务,FlutterView 可能停留在零尺寸。已用延迟 `resizeOverlay` 触发重布局缓解(`AndroidDisplayService.showOverlay`);若复现,再点一次开关或重开悬浮窗。

### 4. 状态栏通知图标未显示

通知已投递(dumpsys 可见)但状态栏小图标未出现 — 模拟器 API 37 的行为,真机待验证。按需求暂缓。

### 5. 实况通知开关开着,但状态栏没有胶囊

按顺序排查:

1. **系统权限要两个都开**(HyperOS):设置 → 通知与控制中心 → 应用 →「**焦点通知**」和「**实时动态**」缺一不可。只开「实时动态」时通知只会显示成普通状态栏通知,不会出现胶囊。原生 Android 对应「实时更新 / Live updates」。
2. **提升是否成功**:`adb logcat -s PulseSightLiveUpdate` 看 `promoted=?`。首条日志为 `false` 属正常(notify 是异步 IPC),稳定后应为 `true`;若一直 `false`,检查 Manifest 是否声明 `POST_PROMOTED_NOTIFICATIONS`、渠道重要性是否为 `IMPORTANCE_MIN`。
3. **是否处于息屏**:息屏/锁屏时我们主动撤销通知(AOD 上不显示),亮屏后会自动补发。
4. **机型差异**:`isSupported()` 只看 `SDK_INT >= 36`;Android 15 及以下该行直接隐藏。部分 ROM 即使 36 也可能不支持提升,此时开启会提示去设置。
5. 通知栏能看到卡片但只有卡片、没有胶囊,说明系统把通知当普通通知处理 —— 多半是第 1 条的权限没开全。

### 6. 界面卡顿 / CPU 占用高

1. **先确认不是 debug 包**:debug 包内存约为 profile 的 2.4 倍(实测 611MB vs 249MB)且 JIT 更慢。用 `flutter build apk --profile` 或 release 评估性能。
2. 采样:见 [development.md](development.md)「性能测量」。
3. 历史坑(已修):`MaterialApp` 曾包在 `Consumer<HomeViewModel>` 里,每秒一次的心率回调都会重算主题(`ColorScheme.fromSeed`)并全树重建,导致静止页面白耗 ~42% 单核。若再次出现“静止页面高 CPU”,优先检查是否有 widget 在大范围监听高频 notifier。

## 构建系统

### 1. Gradle wrapper "Premature EOF" / 反复重新下载

被中断的构建在 `~/.gradle/wrapper/dists/<版本>/<hash>/` 留下损坏的部分下载(无 .ok 标记)。

```bash
rm -rf ~/.gradle/wrapper/dists/gradle-<版本>-<type>
# 或用 curl 走代理手动下载完整 zip 放回该目录
```

### 2. Flutter 引擎产物下载 525 错误(storage.flutter-io.cn)

国内镜像源故障。`unset FLUTTER_STORAGE_BASE_URL` 改走官方 storage.googleapis.com(需代理),代理配置见 development.md。

### 3. Gradle 单测卡死

`flutter test` 正常,但含 `tester.runAsync` + 图片捕获的 widget 测试在特定场景会挂起 — 已移除该类测试(改用纯逻辑断言)。若新增卡住,检查是否在 widget 测试中用了 `toImage`。

### 断开后另一台设备连不上 / 必须退出 App

小米手环同一时间只接受一个中心设备连接。若在 Windows 上点了「断开连接」
后另一台电脑仍连不上,通常是平台侧断连指令被 FBP 的 GATT 操作队列阻塞
(例如服务发现或通知写入尚未返回),物理链路直到进程退出才释放。

本项目已改为:

1. **`device.disconnect(queue: false)` 绕过操作队列**立即下发断连,并以带队列的常规断连作为兜底;
2. 断开时**先释放设备链路,再等待扫描停止**,避免 `stopScan` 卡住时断连指令发不出去。

若仍复现,可在 Windows「设置 → 蓝牙和其他设备」确认手环是否仍显示为「已连接」,
并把当时的 `flutter run` 日志反馈出来。

### Windows 控制台:`Failed to update ui::AXTree ...`

完整日志形如:

```text
[ERROR:flutter/shell/platform/common/accessibility_bridge.cc(114)]
Failed to update ui::AXTree, error: 31 will not be in the tree and is not the new root
```

**`31` 不是错误码,而是一个语义节点 id**。可访问性桥把 Dart 端语义节点
序列化成引擎的 `AXTreeUpdate` 时,若某个节点既不在本次更新里、也无法经由
其它节点的子节点列表挂到根节点上,引擎就拒绝**整帧**更新并打印该日志
(`AXTree::ComputePendingChangesToNode`),于是这一帧的语义树被整体丢弃,
UIA 侧可能停留在空树/过期树上(有报告称同类树状态在 release 构建下会崩溃)。

触发条件(按已确认的先后顺序):

1. **隐藏挂载的 `OverlayPortal` 子树**(最典型:`Material Slider` 的值指示器、
   `Tooltip`、`MenuAnchor`)。`OverlayPortal` 为覆盖层子节点设置了
   `traversalParentIdentifier`;当锚点所在子树被隐藏(例如桌面布局中曾用
   `IndexedStack` 保留的非选中详情页)时,该遍历父节点不存在,
   覆盖层子节点就被序列化成没有父节点的孤儿节点。
2. 滚动容器(旧版 `ListView`)+ `Tooltip` 组合,同样产出孤儿节点
   ([flutter/flutter#182444](https://github.com/flutter/flutter/issues/182444))。

本项目的规避方式:

- 桌面详情面板**只构建当前选中页**,不再用 `IndexedStack` 挂载离屏页
  (样式页有 12 个 `Slider`,正是孤儿节点的来源);
- 窄布局用 `SingleChildScrollView + Column` 而非 `ListView`,
  两处 `Tooltip` 外层增加 `Semantics(container: true)` 语义边界;
- 新增界面时避免在隐藏/离屏子树里挂载 `Slider`、`Tooltip`、`MenuAnchor`
  等使用 `OverlayPortal` 的控件;
- 守护测试:`test/ui/features/home/views/home_view_semantics_test.dart`
  以「非选中页不构建 + 语义树无孤儿节点」断言该行为。

根因在 Flutter 引擎/框架侧(框架修复
[flutter/flutter#190431](https://github.com/flutter/flutter/pull/190431),
引擎侧 PR 仍未合入稳定版),升级到包含修复的 Flutter 版本后可按需放宽上述规避。

> 日志条数 = 启动次数:每次启动(或 hot restart)都会重新发送首帧语义树,
> 因此看到两条相同的 `error: 31` 说明应用被启动了两次,并非持续刷屏。

## 其他

### Flutter 3.50 特有

- `package:flutter/material.dart` 导入已弃用 → 统一用 `package:material_ui/material_ui.dart`(material_ui 是 Material 库的包化版本,Flutter 官方出品)
- `Color.toARGB32()` 替代已弃用的 `Color.value`
- `Object.hash` 参数上限 20 个,字段多时用 `Object.hashAll([...])`
- 隐私:macOS Debug 构建 `FLTEnableImpeller=false` 已写入 Info.plist(Impeller 桌面端透明窗口支持不完整)

### 渲染后端

| 平台 | 后端 | 设置位置 |
|---|---|---|
| macOS | Skia | `macos/Runner/Info.plist`:`FLTEnableImpeller=false` |
| Windows | Skia | `windows/runner/main.cpp`:`project.set_impeller_switch(ImpellerSwitch::Disabled)` |
| Android / iOS | Impeller(默认) | 未改动 |

两端桌面都用 Skia 的原因见 §10(Impeller 在 Windows 上的 saveLayer 字形错位);
macOS 侧另有 Impeller 透明窗口支持不完整的限制。改后端后**必须重新构建**,
`flutter run --enable-impeller` 会覆盖 Skia 设置并复现缺陷。
