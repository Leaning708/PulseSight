# 架构说明

本文描述 PulseSight 的分层架构、数据流、平台实现要点与已知平台陷阱。遵循 `.agents/skills/flutter-apply-architecture-best-practices` 技能规定的 MVVM 分层。

## 总体分层

```
┌──────────────────────────────────────────────────────────────────┐
│ UI 层(MVVM:View + ViewModel)                                    │
│  ui/features/home          主界面(连接管理 + 显示端开关 + 样式设置)│
│  ui/features/overlay       悬浮窗内容(三端复用,OverlayView)       │
│  ui/features/settings      设置页(全局字体,桌面/窄布局共用区块)    │
│  ui/core                   HeartbeatHeart / BpmDisplay / 主题      │
├──────────────────────────────────────────────────────────────────┤
│ Data 层                                                          │
│  data/repositories   HeartRateRepository / SettingsRepository     │
│  data/services       HeartRateSource(抽象)、BLE 数据源 + 传输层、  │
│                      模拟源、心率测量解析                          │
│  data/services/platform  各显示端服务(悬浮窗/菜单栏/通知/字体)      │
├──────────────────────────────────────────────────────────────────┤
│ Domain 层                                                        │
│  domain/models     HeartRateReading / HeartRateHistory /          │
│                    OverlayStyle / HeartRateConnection /           │
│                    HeartRateScenario / HeartRateDevice /          │
│                    HeartRateMode                                  │
└──────────────────────────────────────────────────────────────────┘
```

状态管理:ChangeNotifier MVVM(`provider` 注入),View 用 `ListenableBuilder` 监听。

## 核心数据流

```
SwitchableHeartRateSource(真实 BLE / 模拟,互斥)
  ├─ BleHeartRateSource
  └─ SimulatedHeartRateSource
      └─ bpmStream / connectionStream
      HeartRateRepository               ← 唯一数据出口
        ├─ HomeViewModel                → HomeView(主界面)
        ├─ DesktopOverlayService        → WindowMethodChannel → 桌面悬浮窗引擎
        ├─ MacosMenubarService          → MethodChannel → NSStatusItem
        └─ AndroidDisplayService        ├─ shareData → Android 悬浮窗引擎
                                        └─ MethodChannel → 状态栏持续通知
```

每个显示端服务内部订阅 repository 的广播流并转发;样式(OverlayStyle)变更经同一条链路整包 JSON 推送。

## 真实设备连接(BLE 心率广播)

默认数据源为 `BleHeartRateSource`,通过标准蓝牙心率规范读取设备:

| 层 | 类 | 职责 |
| --- | --- | --- |
| 领域模型 | `HeartRateDevice` | 扫描结果(id / 名称 / RSSI / 是否广播心率服务) |
| 能力接口 | `HeartRateDeviceScanner` | 扫描结果、扫描状态、错误流、指定设备连接;模拟源不实现,UI 据此显隐设备选择弹窗 |
| 数据源 | `BleHeartRateSource` | 连接状态机:扫描 → 连接 → 订阅 → 断线重连;忽略未佩戴时的 0 与异常值 |
| 数据源 | `BleHeartRateTransport` | 插件无关的传输抽象(扫描 / 连接 / 返回 bpm 流),便于无硬件测试 |
| 平台实现 | `FlutterBlueHeartRateTransport` | 基于 `flutter_blue_plus` 的实现;macOS / Android / Windows(WinRT)/ iOS / Linux 通用 |

关键实现点:

- **扫描不做平台层服务过滤**:部分设备(尤其旧固件)不在广播包中声明 0x180D,平台层过滤会直接搜不到;改为扫描全部设备,在 Data 层标记 `advertisesHeartRate`,弹窗默认只显示心率设备,并允许「显示全部蓝牙设备」手动选择
- **连接流程**:`startScan` → 选择设备 → `device.connect()` → `discoverServices()` → 找 0x180D 服务内的 0x2A37 特征值(找不到再按特征值 UUID 全表兜底)→ `setNotifyValue(true)` → 解析 flags(bit0 决定 8/16 位)→ 推送 bpm
- **断线重连**:设备侧断开后按 1s / 2s / 4s 重连三次;手动断开不重连;重连期间状态保持 `connecting`,全部失败后回到 `disconnected` 并显示错误
- **记住上次设备**:小米手环在 GATT 断开后会停止广播设备名与 `0x180D` 服务标记(扫描包变成空名称、无心率服务),但系统侧设备 ID 仍可直接重连。应用把上次连接的设备 ID / 名称持久化(`ble.last_device_id` / `ble.last_device_name`),扫描结果按 ID 合并并把名称补回,以「上次连接」标记显示;即使广播包不再带心率服务,也可点击直接重连,无需在手环上重新开启心率广播
- **错误提示**:蓝牙未开启 / 未授权、未找到心率服务、连接超时等经能力接口的错误流送到 `HomeViewModel.connectionError`,主界面直接展示
- **权限**:macOS 需要 App Sandbox 的 `com.apple.security.device.bluetooth` 与 `NSBluetoothAlwaysUsageDescription`;Android 需要 `BLUETOOTH_SCAN` / `BLUETOOTH_CONNECT`(API 31+)及旧版蓝牙 / 定位权限;插件在首次扫描时触发系统授权
- **真实 / 模拟模式切换**:`SwitchableHeartRateSource` 同时持有两个数据源,通过 `HeartRateModeSource` 暴露当前模式与切换方法。切换时先同步摘除旧源的事件转发,再异步断开旧源物理链路并接入新源,保证任意时刻只有一路数据;模式持久化在 `heart_rate.mode`,入口位于「连接设备」弹窗底部的「使用模拟数据」;模拟模式下自动开始模拟,并在连接按钮下方内联展示低 / 中 / 高三档场景选择,「停止模拟」回到真实设备模式。`--dart-define=PULSESIGHT_SIMULATE_HEART_RATE=true` 仅作为无历史设置时的初始默认值

## 模拟心率场景(HeartRateScenario)

模拟心率是产品功能而非开发妥协:低(静息/睡眠,45–62 bpm)、中(日常,62–95 bpm)、高(运动,118–175 bpm)三档,枚举常量携带各档基准值与波动区间。

- **能力接口**:`HeartRateScenarioSource`(与 `HeartRateSource` 分离)——场景切换是模拟源特有能力,真实 BLE 源没有该概念。Repository 以 `scenarioSource` 能力探测转发,真实源返回 null,上层据此显隐场景选择 UI,替换数据源时上层无需改动
- **生成算法**:沿用"随机游走 + 向场景基准值回归";当前值在场景区间外(刚切换)时不钳制,由回归项逐拍自然过渡(约 8–15 秒),避免瞬间跳变;连接建立时以场景基准值起步
- **UI**:`HomeView._ScenarioSection`(SegmentedButton 低/中/高),经 `HomeViewModel.setScenario` 切换并持久化
- **持久化**:`SettingsKeys.simulatedScenario`(枚举名字符串);`main.dart` 启动时先读设置再构造数据源,保证 UI 与实际生成参数一致

## 悬浮窗样式系统(OverlayStyle)

不可变配置模型,覆盖:心形/数字大小与颜色、数字位置(上/下/左/右/隐藏)、bpm 标签开关、ECG 样式(关/直线/单峰/经典/数字)、ECG 颜色、心形与数字律动开关、辉光透明度/半径、背景板颜色/透明度/宽高。

- 持久化:`SettingsRepository`(SharedPreferences,`overlay.*` 键,类型注册表驱动读写)
- 推送:`_applyOverlayStyle` → 桌面 `WindowController.invokeMethod('update', {...style})` / Android `shareData({...style})` — 整包 JSON,悬浮窗引擎 `OverlayStyle.fromJson` 还原
- 三态联动:心形律动 / 文字律动 / 辉光强度 三者独立开关,可组合出 8 种动效状态

## 各平台显示端实现

### 桌面悬浮窗(macOS / Windows 两种实现)

两端共用 `DesktopOverlay` 抽象(`show/hide/setPassthrough/setStyle`),
`HomeViewModel` 与 UI 完全无感;差异只在窗口宿主:

| 平台 | 实现 | 窗口宿主 | 状态传递 |
|---|---|---|---|
| macOS | `DesktopOverlayService` | `desktop_multi_window` 进程内副窗口(第二个引擎) | `WindowController.invokeMethod`(跨窗口通道) |
| Windows | `WindowsOverlayProcessService` | **独立子进程**(同一个 exe 以 `--overlay-process` 自举) | 回环 TCP + 换行 JSON(`overlay_ipc.dart`) |

> Windows 之所以另起进程:Flutter 的 Windows 嵌入层不支持单进程多引擎,
> 第二个视图会重置平台线程的 EGL current context,导致 `flutter_windows.dll`
> 随机 `0xc0000005`(详见 [troubleshooting §10](troubleshooting.md))。
> 这是**临时方案**,官方 Desktop Windowing API 转正后应回到单引擎多视图,
> 见 [TODO.md](../TODO.md)。

共用部分:

- 窗口样式:`windowManager`(window_manager 0.5.2)设置无边框
  (`setAsFrameless`)、置顶、跳过任务栏(仅 Windows)、右下角初始定位
  (macOS 用原生 `NSScreen.visibleFrame`;Windows 用 `setAlignment` + 边距)
- 纯透明窗口在 Flutter 3.50 桌面端不可实现(引擎层限制)——采用深色底板样式,
  底板颜色/透明度/宽高均可调
- 拖动:`onPanStart → windowManager.startDragging()`
- 悬浮窗内容:两端都直接用 `OverlayView` + `OverlayViewModel`
  (macOS `DesktopOverlayPage`;Windows `OverlayProcessPage`)
- 心率折线图:`HeartRateChart`(CustomPainter)置于悬浮窗底部

Windows 子进程要点:

- 由主进程 `OverlayHostLink` 绑定 `127.0.0.1:0` 后拉起同名 exe,
  子进程连回该端口;绑定回环地址不会触发防火墙弹窗
- 子进程启动即隐藏,配置完窗口后回 `ready`,主进程再补发 `show` 与最新快照,
  避免闪烁与丢帧
- 主进程退出/链路断开时子进程自行退出;主进程侧还有兜底强杀
- 卡片式容错:连续启动失败 3 次后熔断,不再反复拉起

### macOS 菜单栏心率

- 原生 `NSStatusItem`(`MainFlutterWindow.swift`),无第三方依赖
- MethodChannel `pulsesight/menubar`:`setVisible(bool)` / `update({bpm, connected})`
- 标题 `♥ 72`(红色,等宽数字)或弱化 `♥ --`(未连接);菜单含「显示主窗口」「退出」
- 附带:SystemFontListSupport 通道(`pulsesight/fonts`)枚举 CoreText 字体族供字体下拉

### Android 悬浮窗

- `flutter_overlay_window`:SYSTEM_ALERT_WINDOW 权限流 + 独立 isolate 悬浮窗引擎(`overlayMain` 入口,**必须定义在 main.dart 根库**)
- 拖动由插件原生处理;`showOverlay` 时按开关传入 `positionGravity`
  (`auto` = 松手吸附左右边缘,`none` = 自由停放)与 `startPosition`
- **触摸穿透**:`updateFlag(clickThrough / defaultFlag)` 实时切换
  `FLAG_NOT_TOUCHABLE`;与桌面端「鼠标穿透」分开命名
- **位置记忆**:显示期间主 isolate 每 1.2s `getOverlayPosition()` 读回位置,
  变化才落盘(`android_overlay.x/y`)。原生推送走的是被悬浮窗引擎覆盖的
  messenger,主引擎收不到,故以轮询为准
- 数据:主 isolate `shareData({bpm, status, style})` → 悬浮窗 isolate `overlayListener`
- 深色卡片样式,颜色跟随「心电图颜色」,尺寸跟随背景板宽高
- Manifest:SYSTEM_ALERT_WINDOW、POST_NOTIFICATIONS、FOREGROUND_SERVICE(_SPECIAL_USE)、OverlayService 注册

### Android 状态栏(持续通知)

- MethodChannel `pulsesight/status_bar`:`requestPermission` / `setEnabled` / `update({bpm, status})`
- NotificationCompat 持续通知(setOngoing + setOnlyAlertOnce),channel `heart_rate_status`,静态心形 drawable 小图标
- API 33+ 动态请求 POST_NOTIFICATIONS 权限

### Android 实况通知(Live Updates / 状态栏胶囊)

- MethodChannel `pulsesight/live_update`:`isSupported` / `canPostPromotedNotifications` /
  `openSettings` / `setEnabled` / `update({bpm, status, deviceName, isSimulated})` / `cancel`,
  以及原生 → Dart 的 `onDismissed`
- 独立渠道 `heart_rate_live_update`、独立通知 ID 10087,与「状态栏」持续通知互不覆盖;
  分离渠道是因为两者的生命周期与静音策略不同(实况只覆盖连接期间),而不是旧渠道
  `IMPORTANCE_LOW` 不合规——官方只禁止 `IMPORTANCE_MIN`
- 提升为胶囊的必要条件:Manifest 声明 `POST_PROMOTED_NOTIFICATIONS`(非运行时权限)、
  `setOngoing(true)`、`setRequestPromotedOngoing(true)`、有 contentTitle、不用
  RemoteViews / setColorized / groupSummary、渠道非 `IMPORTANCE_MIN`
- **能力与授权分两层**(与现有能力位一致的语义):
  - **系统能力** `isSupported()` = `Build.VERSION.SDK_INT >= 36`。决定 UI 是否渲染
    「实况通知」行(不支持则**直接隐藏**,不置灰);
  - **用户授权** `canPostPromotedNotifications()`,需要**两个开关同时满足**:
    1. Android 标准 `POST_PROMOTED_NOTIFICATIONS`(HyperOS 设置里的「实时动态」);
    2. 小米 `焦点通知`(`content://miui.statusbar.notification.public` 的
       `canShowFocus`,仅当 `notification_focus_protocol >= 3` 时校验)。
    **实测:只开「实时动态」不开「焦点通知」时,通知只显示成普通状态栏通知,没有胶囊**,
    所以必须一并校验。失败返回 `promotionPermissionRequired`,UI 弹出说明对话框
    (写明两个开关缺一不可 + 各系统叫法)并给出「去设置」直达入口;
  - **这个开关在各系统中叫法不同**,对话框里逐一列出,避免用户逐个试:
    HyperOS 显示为「**焦点通知**」与「**实时动态**」(设置 → 通知与控制中心 → 应用),
    原生 Android 显示为「实时更新 / Live updates」,部分 ROM 叫「优先/重要通知」;
  - `setRequestPromotedOngoing` 虽是 API 36.1 才进公开 API,但 `NotificationCompat`
    在 36.0 上通过 extras(`android.requestPromotedOngoing`)下发,配合厂商回移植同样有效;
  - 能力位在 `main()` 里 `await isLiveUpdateSupported()` 预先查好后作为构造参数注入
    ViewModel,因此与其他能力位一样是**同步**的,首帧即可确定显隐(不会晚一帧插入跳动)
- **只覆盖连接期间**:连接中给出短窗口(`liveUpdateConnectingGrace`,默认 5s),超时未连上
  即撤销;断开立即 `cancel`,重连自动恢复,避免状态栏长期挂着 `--`
- **节流与去重**:按 `(bpm, status, deviceName, isSimulated)` 去重;连接状态变化立即下发,
  心率数值变化按 `liveUpdateMinInterval`(默认 1000ms)合并推送
- **用户划掉**:`setDeleteIntent` + `RECEIVER_NOT_EXPORTED` 广播接收器回调 Dart,
  上层把开关复位并落盘,不反复重弹
- 诊断:`adb logcat -s PulseSightLiveUpdate` 可看到 `sdk/fullSdk/canPostPromoted/
  promotable/promoted`;其中 `promoted` 读自已发布通知的 `FLAG_PROMOTED_ONGOING`,
  是「系统到底有没有提升」的唯一硬证据(首条日志为 false 属正常,notify 是异步 IPC)

### 小米超级岛(焦点通知)—— 暂不实现

**结论:本仓库不实现小米超级岛,只保留 Android 16 实况通知。**

原因(2026-11 实测 + 官方文档):

- **高级能力必须先在小米平台开通**。按[接入流程](https://dev.mi.com/xiaomihyperos/documentation/detail?pId=2132),
  走通需要:企业开发者认证(**需通过法大大企业实名认证**、不接受个人开发者)→ 应用**已上架**
  小米应用商店 → 控制台启用「小米超级岛」服务并配置签名指纹 → 场景预审 → 正式方案审核 →
  设备白名单(30 天、最多 10 台)→ 上线验证 → 灰度 7~15 天;
  Manifest 还必须配置 `com.xiaomi.xms.APP_ID` 供本地鉴权。
- **未开通时私有参数会被丢弃**。实机日志(`IslandTemplateFactory` / `NotifySyncService`)
  显示:我们的 `miui.focus.param` 虽然被识别成 `focusExtra`,但真正渲染时系统用
  **自己从 Android 字段合成的模板**替代了它(`islandProperty=2`、图标换成
  `miui.focus.pic_liveupdate`、数字取 `shortCriticalText`),因此 `highlightColor` /
  `colorTitle` 等字段一律不生效。
- **免费但门槛是资质**。官方 Q&A 明确「焦点通知…暂不涉及收费」,所以卡的不是钱,
  而是企业主体与上架审核。本项目为个人自用、不上架,故不具备条件。

**替代方案(已实现)**:Android 16 实况通知在 HyperOS 上会被系统转译成挖孔周围的胶囊
(带红心 + 心率),零资质、零审核即可获得接近的观感;差别在于无法自定义岛上文案/颜色、
没有 AOD 文案与拖拽分享。

**将来若要接入**:在上面流程走通后,按[开发指南](https://dev.mi.com/xiaomihyperos/documentation/detail?pId=2131)
恢复 `MiuiIslandController`/`MiuiIslandSupport`(可从本文件历史提交取回),注意
`textInfo` 的强调开关官方示例写作 **`useHighLight`**,颜色为 **AARRGGBB**,
载荷上限 **3072 字节**,`timeout` 单位分钟、`islandTimeout` 单位秒。

- 厂商文档(长期跟进用):
  - 开发指南 <https://dev.mi.com/xiaomihyperos/documentation/detail?pId=2131>
  - 摘要态设计规范 <https://dev.mi.com/xiaomihyperos/documentation/detail?pId=2143>
  - 展开态设计规范 <https://dev.mi.com/xiaomihyperos/documentation/detail?pId=2142>
  - 常见 Q&A <https://dev.mi.com/xiaomihyperos/documentation/detail?pId=2146>
  - 接入流程 <https://dev.mi.com/xiaomihyperos/documentation/detail?pId=2132>

### macOS 菜单栏与字体枚举(原生)

- `SystemFontListSupport` 通道 `pulsesight/fonts`:`list` → `CTFontManagerCopyAvailableFontFamilyNames()` 过滤隐藏项排序返回

### OBS 浏览器源叠加层(macOS / Windows)

- 用途:悬浮窗内容只在 OBS 录制/推流画面可见,桌面不显示任何窗口(OS 无法做到"桌面隐形但屏幕采集可见",故走浏览器源方案)
- `ObsOverlayService`(dart:io 实现,**零新依赖**):仅绑定 `127.0.0.1:9423`(`ObsOverlayService.defaultPort`;测试注入 port 0 由系统分配)
  - `GET /` → 自包含 HTML 叠加页(`obs_overlay_page.dart` 内嵌字符串,无外部资源)
  - `GET /ws` → WebSocket;连接即推快照 `{status, bpm, style, history}`(style 为 `OverlayStyle.toJson()`),此后任一变化整包广播
- 页面视觉逻辑从 Flutter 端精确移植(注释标注来源):脉冲序列 = `HeartbeatPulse.pulseSequence`;ECG = `_ecgWave`/`ecgDrawInfo`(五样式 + 相位 0 不绘制防白点);折线图 = `HeartRateChartPainter` 算法;未连接灰心 = `AppTheme.heartIdle`
- ⚠️ **同步维护约束**:页面是 Flutter 端视觉逻辑的手工移植,修改悬浮窗相关视觉行为(脉冲/ECG/折线图/样式应用)时必须同步修改 `obs_overlay_page.dart` 的对应移植函数——对照表与操作清单见 `docs/obs-overlay-parity.md`
- 使用方式:主界面开启「OBS 浏览器源」开关 → 复制显示的 URL → OBS 添加「浏览器」源粘贴即可;录制/推流画面可见、桌面不显示任何窗口
- 开关 `SettingsKeys.obsOverlayEnabled`(`Future<bool>` 失败契约:端口占用返回 false、状态不落盘);init 恢复时启动失败回落为关闭;样式经 `_applyOverlayStyle` → `setStyle` 推送
- 页面端:WS 断线 2 秒自动重连;OBS 源尺寸小于面板时等比缩小(FittedBox 行为)

## 性能:主题与重建范围

- `PulseSightApp` 用 `Selector<HomeViewModel, ({String? font, ThemeMode mode})>`
  只订阅主题相关字段,并用 `_ensureThemes` 按字体族缓存 `ThemeData`。
- **踩过的坑**:早期用 `Consumer<HomeViewModel>` 直接包住 `MaterialApp`,
  导致每次心率回调(约 1.25 次/秒)都重建 `MaterialApp`、重跑
  `AppTheme.lightWithFont` / `darkWithFont`(内部 `ColorScheme.fromSeed` 会做
  HCT 色彩计算,涉及 `pow` / `matrixMultiply`),并因 ThemeData 身份变化触发
  整棵树重建。实测在 120Hz 机型上:设置页(静止页面)白耗 **42% 单核**,
  主界面 113%;改为只订阅主题字段 + 缓存主题后降到 **5.2% / 95%**。
- 心跳动画本身在 120Hz 屏上约占用 90% 单核,属于"持续动画+高刷"的固有成本;
  心形 CustomPaint 外包了 `RepaintBoundary`,并把被覆盖页面的 Ticker 暂停
  (`appRouteObserver` + `RouteAware`)。

## 心率折线图(HeartRateChart)

- 纯 CustomPainter:水平网格线 + 面积填充 + 深色可读性描边 + ecgColor 折线 + 末端白描边当前点
- Y 轴动态范围(数据 min/max ±5bpm,跨度 ≥20bpm);X 轴铺满可用宽度,数据满后左移(滚动)
- 数据源:`HeartRateHistory`(定长 40 点缓冲)由 OverlayViewModel / HomeViewModel 分别维护(悬浮窗引擎与主界面各自独立)

## 心率动效(HeartbeatHeart)

- CustomPainter 绘制 Material 标准心形路径 + 自定义色渐变(亮部由主色向白插值)+ 高光 + 脉冲辉光
- **相位驱动**:painter 仅接收 `phase`(0~1),缩放系数 = `pulseSequence().evaluate(phase)` — 心形与文字共享同一相位即天然同步
- 三种驱动模式:内部控制器自驱动(独立使用)/ 外部 phase(OverlayView,与文字同步)/ 静止(未连接灰心)
- ECG 五样式:关 / 直线 / 单峰 / 经典 P-QRS-T / 数字(心内 TextPainter 绘制 bpm)
- 辉光:双层(内亮 + 外柔),强度倍率作用于模糊半径与透明度

## 数据源与能力接口

`HeartRateSource`(`lib/data/services/heart_rate_source.dart`)只要求心率与连接状态两路数据;真实设备扫描是独立能力,由 `HeartRateDeviceScanner` 探测:

```dart
abstract interface class HeartRateSource {
  Stream<int> get bpmStream;
  Stream<HeartRateConnection> get connectionStream;
  HeartRateConnection get status;
  int? get currentBpm;
  Future<void> connect();
  Future<void> disconnect();
  void dispose();
}
```

模拟源额外实现 `HeartRateScenarioSource`(场景切换),BLE 源额外实现 `RealHeartRateSource`(同时具备 `HeartRateSource` 与 `HeartRateDeviceScanner`);`SwitchableHeartRateSource` 实现 `HeartRateModeSource`,负责二选一与互斥切换。`HeartRateRepository` 以 `scenarioSource` / `deviceScanner` / `modeSource` 暴露能力,UI 按能力与当前模式渲染,不依赖具体数据源。若未来接入其他协议(如厂商私有 GATT),实现对应接口并接入可切换数据源即可。

## 关键依赖版本(勿随意升级)

| 包 | 版本 | 说明 |
| --- | --- | --- |
| flutter_blue_plus | 2.3.15 | BLE 扫描 / 连接 / 订阅;Darwin 端走 Swift Package Manager,Windows 端由 `flutter_blue_plus_winrt` 提供 |
| window_manager | **0.5.2 固定** | 0.6+ 重写为进程级绑定(nativeapi),与 desktop_multi_window 多引擎子窗口不兼容;0.5.x 为引擎级绑定。另:0.7 移除了 legacy API |
| desktop_multi_window | 0.3.1 | 副窗口创建 + 跨窗口通信(unidirectional channel) |
| flutter_overlay_window | 1.0.2(内置副本) | Android 悬浮窗;`third_party/flutter_overlay_window` 打了旋转边界 / 运行时吸附 / 位置回传等补丁,见其 `PATCHES.md`。showOverlay 尺寸单位为物理像素 |
| flutter_colorpicker | 1.1.0 | 颜色选择器(需 Material 祖先,见排障手册) |
| provider | 6.x | DI(遵循架构技能规范) |
| shared_preferences | 2.x | 样式/开关持久化(SharedPreferencesAsync) |
| androidx.core | 1.17.0 | Android 16 提升通知所需(`setRequestPromotedOngoing` / `setShortCriticalText`);1.19.x 要求 compileSdk 37,勿升 |

## macOS 平台陷阱清单(高频踩坑)

1. **`setSkipTaskbar(true)` = 应用变 accessory**:NSApplication 进程级单例,副窗口调用会隐藏整个应用的 Dock 图标并让主窗口失去鼠标事件。macOS 永远不要调用。
2. **悬浮窗透明三件套**(详见上文):isOpaque × 2 + FlutterViewController.backgroundColor。
3. **CLT 与 Xcode 版本必须一致**,否则 xcodebuild 插件加载失败。
4. **CocoaPods 必须与 Homebrew Ruby 大版本匹配**,旧 gem shim 会抢占 PATH。
5. 鼠标穿透开启时,主窗口对一切鼠标事件透明(包括自动化工具的合成事件)— 自动化驱动前先关闭穿透。
6. **蓝牙权限**:App Sandbox 必须勾选 Bluetooth(`com.apple.security.device.bluetooth`),否则 `adapterState` 一直是 `unauthorized`;`Info.plist` 需要 `NSBluetoothAlwaysUsageDescription`。首次扫描会弹系统授权,拒绝后要到「系统设置 → 隐私与安全性 → 蓝牙」重新打开。
7. **交通灯位置**:隐藏标题栏后系统红绿灯默认贴左(约 7pt),与 Flutter 内容 16pt 边距不对齐。`MainFlutterWindow` 在启动、获得焦点、缩放与退出全屏后把三个标准按钮整体移到 20pt,使关闭按钮中心对准标题行心形图标中心;全屏时交给系统管理。
