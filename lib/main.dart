import 'dart:async';
import 'dart:io';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

import 'data/repositories/heart_rate_repository.dart';
import 'data/repositories/settings_repository.dart';
import 'data/services/ble_heart_rate_source.dart';
import 'data/services/platform/android_display_service.dart';
import 'data/services/platform/desktop_overlay_service.dart';
import 'data/services/platform/flutter_blue_heart_rate_transport.dart';
import 'data/services/platform/macos_app_menu_service.dart';
import 'data/services/platform/macos_menubar_service.dart';
import 'data/services/platform/obs_overlay_service.dart';
import 'data/services/platform/overlay_ipc.dart';
import 'data/services/platform/windows_overlay_process_service.dart';
import 'data/services/simulated_heart_rate_source.dart';
import 'data/services/switchable_heart_rate_source.dart';
import 'domain/models/heart_rate_mode.dart';
import 'domain/models/heart_rate_scenario.dart';
import 'ui/core/localization/app_localization.dart';
import 'ui/core/navigation/app_route_observer.dart';
import 'ui/core/theme/app_theme.dart';
import 'ui/features/home/view_models/home_view_model.dart';
import 'ui/features/home/views/home_view.dart';
import 'ui/features/overlay/views/android_overlay_page.dart';
import 'ui/features/overlay/views/desktop_overlay_page.dart';
import 'ui/features/overlay/views/overlay_process_page.dart';

/// 首次启动(尚无持久化模式)时是否默认使用模拟数据源。
///
/// 运行时可在主界面「真实设备 / 模拟模式」之间切换;该编译开关只作为
/// 没有历史设置时的初始默认值,便于无设备环境启动。
/// `flutter run --dart-define=PULSESIGHT_SIMULATE_HEART_RATE=true`
const bool simulateHeartRate = bool.fromEnvironment(
  'PULSESIGHT_SIMULATE_HEART_RATE',
);

/// 应用入口。
///
/// 三种身份共用同一个可执行文件:
/// 1. **主窗口**(各平台):正常启动主界面;
/// 2. **Windows 悬浮窗子进程**:由主进程以
///    `--overlay-process --overlay-port=<port>` 拉起,只渲染悬浮窗
///    (见 [OverlayProcessPage]);原因见 [WindowsOverlayProcessService]。
/// 3. **macOS 悬浮窗副窗口**:desktop_multi_window 以同一入口启动第二个引擎,
///    通过 [WindowController.arguments] 区分(macOS 进程内方案保持不变)。
///
/// 注意:Android 悬浮窗入口 [overlayMain] 也必须定义在 main.dart——
/// flutter_overlay_window 的 DartEntrypoint 只在根库中解析入口函数。
Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();

  // Windows 悬浮窗子进程:最先判定,避免进入主界面逻辑。
  final overlayPort = overlayProcessPort(args);
  if (overlayPort != null) {
    await _runOverlayProcess(overlayPort);
    return;
  }

  // macOS 悬浮窗副窗口(进程内第二个引擎)。
  if (Platform.isMacOS) {
    final controller = await WindowController.fromCurrentEngine();
    if (controller.arguments == DesktopOverlayService.overlayWindowArgument) {
      runApp(const _DesktopOverlayApp());
      return;
    }
  }
  await _runMainApp();
}

/// 连接主进程并渲染悬浮窗子进程界面。
Future<void> _runOverlayProcess(int port) async {
  final link = OverlayClientLink();
  runApp(_OverlayProcessApp(link: link, port: port));
}

Future<void> _runMainApp() async {
  // 主窗口桌面配置:默认尺寸、最小尺寸与窗口标题;隐藏原生标题栏,
  // 由主界面顶部栏承担拖拽与窗口控制(macOS 保留红绿灯)。
  if (Platform.isMacOS || Platform.isWindows) {
    await windowManager.ensureInitialized();
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(
        size: Size(1120, 760),
        minimumSize: Size(880, 620),
        center: true,
        title: 'PulseSight',
        titleBarStyle: TitleBarStyle.hidden,
      ),
      () async {
        await windowManager.show();
        await windowManager.focus();
      },
    );
  }

  final settings = SharedPreferencesSettingsRepository();
  // 启动时先恢复持久化的模拟场景,再构造数据源,
  // 使连接前的 UI 场景选择与实际生成参数一致。
  final stored = await settings.loadAll();
  final storedMode = stored[SettingsKeys.heartRateMode] as String?;
  final HeartRateMode initialMode;
  if (storedMode != null) {
    initialMode = HeartRateMode.fromString(storedMode);
  } else if (simulateHeartRate) {
    initialMode = HeartRateMode.simulated;
  } else {
    initialMode = HeartRateMode.real;
  }
  // 两种数据源同时构建、按模式互斥启用:真实 BLE(标准心率服务 0x180D)
  // 与模拟心率。
  final source = SwitchableHeartRateSource(
    real: BleHeartRateSource(FlutterBlueHeartRateTransport()),
    simulated: SimulatedHeartRateSource(
      scenario: HeartRateScenario.fromString(
        stored[SettingsKeys.simulatedScenario] as String?,
      ),
    ),
    mode: initialMode,
  );
  final repository = HeartRateRepository(source: source);

  final DesktopOverlay? desktopOverlay;
  // macOS 用进程内副窗口(稳定);Windows 用独立进程,规避 Flutter Windows
  // 嵌入层不支持单进程多引擎的限制(见 WindowsOverlayProcessService)。
  if (Platform.isMacOS) {
    desktopOverlay = DesktopOverlayService(repository: repository);
  } else if (Platform.isWindows) {
    desktopOverlay = WindowsOverlayProcessService(repository: repository);
  } else {
    desktopOverlay = null;
  }

  final MenubarDisplay? menubar;
  if (Platform.isMacOS) {
    menubar = MacosMenubarService(repository: repository);
  } else {
    menubar = null;
  }

  // 应用菜单(「显示」菜单的显示端开关条目),仅 macOS 有原生菜单。
  final AppMenuDisplay? appMenu;
  if (Platform.isMacOS) {
    appMenu = MacosAppMenuService();
  } else {
    appMenu = null;
  }

  final AndroidDisplay? androidDisplay;
  if (Platform.isAndroid) {
    androidDisplay = AndroidDisplayService(repository: repository);
  } else {
    androidDisplay = null;
  }

  // 实况通知的能力位需要问原生;在 runApp 前查好并注入,UI 首帧即可确定
  // 是否渲染该开关行,避免列表晚一帧插入造成跳动。
  final androidLiveUpdateSupported =
      await androidDisplay?.isLiveUpdateSupported() ?? false;

  final ObsOverlayDisplay? obsOverlay;
  if (Platform.isMacOS || Platform.isWindows) {
    obsOverlay = ObsOverlayService(repository: repository);
  } else {
    obsOverlay = null;
  }

  final viewModel = HomeViewModel(
    repository: repository,
    settings: settings,
    desktopOverlay: desktopOverlay,
    menubar: menubar,
    appMenu: appMenu,
    androidDisplay: androidDisplay,
    obsOverlay: obsOverlay,
    androidLiveUpdateSupported: androidLiveUpdateSupported,
  );
  unawaited(viewModel.init());

  runApp(
    MultiProvider(
      providers: [
        Provider<HeartRateRepository>.value(value: repository),
        ChangeNotifierProvider<HomeViewModel>.value(value: viewModel),
      ],
      child: const PulseSightApp(),
    ),
  );
}

/// 主窗口应用。
class PulseSightApp extends StatefulWidget {
  /// 创建应用根组件。
  const PulseSightApp({super.key});

  @override
  State<PulseSightApp> createState() => _PulseSightAppState();
}

class _PulseSightAppState extends State<PulseSightApp> {
  /// 已构建主题对应的字体族;null 且 [_lightTheme] 为 null 表示尚未构建。
  String? _themeFont;
  ThemeData? _lightTheme;
  ThemeData? _darkTheme;

  /// 按字体族缓存主题。
  ///
  /// `AppTheme.lightWithFont` 内部会跑 `ColorScheme.fromSeed`(material_color_utilities
  /// 的 HCT 计算,涉及 pow/matrixMultiply),单次开销可达数十毫秒。若在
  /// ViewModel 每次 notify 时重建,心率一秒一次就会把整棵树连同主题一起重算,
  /// 实测在 120Hz 机型上白耗约 40% 单核。
  void _ensureThemes(String? fontFamily) {
    if (_lightTheme != null && _themeFont == fontFamily) return;
    _themeFont = fontFamily;
    _lightTheme = AppTheme.lightWithFont(fontFamily);
    _darkTheme = AppTheme.darkWithFont(fontFamily);
  }

  @override
  Widget build(BuildContext context) {
    // 只订阅「主题相关」的两个字段:心率/连接等变化不再触发 MaterialApp 重建。
    return Selector<HomeViewModel, ({String? font, ThemeMode mode})>(
      selector: (_, viewModel) =>
          (font: viewModel.globalFontFamily, mode: viewModel.themeMode),
      builder: (context, themeState, _) {
        _ensureThemes(themeState.font);
        return MaterialApp(
          title: 'PulseSight',
          debugShowCheckedModeBanner: false,
          // 页面被覆盖时暂停动画需要路由回调。
          navigatorObservers: [appRouteObserver],
          // 语言必须显式声明:否则默认 supportedLocales 只有 en_US,
          // 中文文本会按英文 locale 选择字形与回退字体。
          localizationsDelegates: AppLocalization.delegates,
          supportedLocales: AppLocalization.supportedLocales,
          // 全局字体由设置页维护,同时作为悬浮窗字体的默认值。
          theme: _lightTheme,
          darkTheme: _darkTheme,
          // 主题模式由 HomeViewModel 持久化与切换。
          themeMode: themeState.mode,
          // 状态栏 / 导航栏统一走深色:浅色主题下若由界面按主题自绘,顶部会
          // 出现一条与深色舞台撞色的浅色横带。App 内文字与图标始终为浅色。
          builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
            value: SystemUiOverlayStyle.light.copyWith(
              statusBarColor: AppTheme.stageColor,
              systemNavigationBarColor: AppTheme.stageColor,
            ),
            child: child ?? const SizedBox.shrink(),
          ),
          home: HomeView(viewModel: context.read<HomeViewModel>()),
        );
      },
    );
  }
}

/// 桌面悬浮窗副窗口应用,运行于独立引擎(仅 macOS 使用)。
class _DesktopOverlayApp extends StatelessWidget {
  const _DesktopOverlayApp();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PulseSight Overlay',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      home: const DesktopOverlayPage(),
    );
  }
}

/// Windows 悬浮窗**子进程**应用:连接主进程后渲染悬浮窗。
class _OverlayProcessApp extends StatefulWidget {
  const _OverlayProcessApp({required this.link, required this.port});

  final OverlayClientLink link;
  final int port;

  @override
  State<_OverlayProcessApp> createState() => _OverlayProcessAppState();
}

class _OverlayProcessAppState extends State<_OverlayProcessApp> {
  bool _connected = false;

  @override
  void initState() {
    super.initState();
    unawaited(_connect());
  }

  Future<void> _connect() async {
    try {
      await widget.link.connect(widget.port);
      if (mounted) setState(() => _connected = true);
    } on Object {
      // 主进程已退出或端口失效:保持空白透明界面,由主进程负责回收。
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_connected) {
      // 连接完成前不渲染内容,避免出现空白窗口闪烁。
      return const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: Colors.transparent),
      );
    }
    return MaterialApp(
      title: 'PulseSight Overlay',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      home: OverlayProcessPage(link: widget.link),
    );
  }
}

/// Android 悬浮窗独立入口。
///
/// flutter_overlay_window 会在独立 isolate 中调用 [overlayMain];
/// 必须带 `@pragma('vm:entry-point')` 防止被裁剪,且必须位于
/// main.dart(入口解析只在根库中进行)。
@pragma('vm:entry-point')
void overlayMain() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const _AndroidOverlayApp());
}

/// Android 悬浮窗应用。
class _AndroidOverlayApp extends StatelessWidget {
  const _AndroidOverlayApp();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PulseSight Overlay',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      home: const AndroidOverlayPage(),
    );
  }
}
