import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pulse_sight/data/repositories/heart_rate_repository.dart';
import 'package:pulse_sight/data/services/platform/android_display_service.dart';
import 'package:pulse_sight/data/services/platform/desktop_overlay_service.dart';
import 'package:pulse_sight/ui/features/home/view_models/home_view_model.dart';
import 'package:pulse_sight/ui/features/home/views/sections/display_toggles_section.dart';

import '../home_view_model_test.dart'
    show
        FakeAndroidDisplay,
        FakeDesktopOverlay,
        FakeObsOverlayDisplay,
        FakeScenarioHeartRateSource,
        FakeSettingsRepository;

void main() {
  /// 渲染显示端开关区;返回 viewModel 便于断言。
  Future<HomeViewModel> pumpSection(
    WidgetTester tester, {
    DesktopOverlay? desktopOverlay,
    AndroidDisplay? androidDisplay,
  }) async {
    final repository = HeartRateRepository(
      source: FakeScenarioHeartRateSource(),
    );
    final viewModel = HomeViewModel(
      repository: repository,
      settings: FakeSettingsRepository(),
      desktopOverlay: desktopOverlay,
      obsOverlay: FakeObsOverlayDisplay(),
      androidDisplay: androidDisplay,
    );
    await viewModel.init();
    addTearDown(() {
      viewModel.dispose();
      repository.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ListenableBuilder(
              listenable: viewModel,
              builder: (context, _) =>
                  DisplayTogglesSection(viewModel: viewModel),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    return viewModel;
  }

  testWidgets('支持桌面悬浮窗时渲染开关与穿透行(穿透默认禁用)', (tester) async {
    await pumpSection(tester, desktopOverlay: FakeDesktopOverlay());

    expect(find.text('桌面悬浮窗'), findsOneWidget);
    expect(find.text('鼠标穿透'), findsOneWidget);
    // 悬浮窗未开启时穿透开关应由 onChanged == null 呈现禁用态。
    final switches = tester.widgetList<Switch>(find.byType(Switch)).toList();
    expect(switches, hasLength(greaterThanOrEqualTo(2)));
    expect(switches.first.onChanged, isNotNull, reason: '桌面悬浮窗开关应可操作');
    expect(switches[1].onChanged, isNull, reason: '悬浮窗关闭时穿透不可操作');
  });

  testWidgets('不支持桌面悬浮窗的平台不渲染悬浮窗相关行', (tester) async {
    await pumpSection(tester);

    expect(find.text('桌面悬浮窗'), findsNothing);
    expect(find.text('鼠标穿透'), findsNothing);
    // OBS 浏览器源仍然可用。
    expect(find.text('OBS 浏览器源'), findsOneWidget);
  });

  testWidgets('支持实况通知时渲染开关行且可操作', (tester) async {
    final display = FakeAndroidDisplay()..notificationPermissionGranted = true;
    final viewModel = await pumpSection(tester, androidDisplay: display);

    expect(find.text('实况通知'), findsOneWidget);
    expect(find.text('连接期间在状态栏胶囊展示当前心率'), findsOneWidget);

    await tester.tap(find.text('实况通知'));
    await tester.pumpAndSettle();

    expect(viewModel.androidLiveUpdateEnabled, isTrue);
    expect(display.calls, contains('liveUpdate(true)'));
  });

  testWidgets('缺少实况通知授权时弹出说明对话框并写明系统开关名', (tester) async {
    final display = FakeAndroidDisplay()
      ..notificationPermissionGranted = true
      ..liveUpdatePromotionGranted = false;
    await pumpSection(tester, androidDisplay: display);

    await tester.tap(find.text('实况通知'));
    await tester.pumpAndSettle();

    expect(find.text('需要先允许系统实况通知'), findsOneWidget);
    // 必须写明系统里可能的开关名称与路径,否则用户只能逐个试。
    expect(find.textContaining('焦点通知'), findsWidgets);
    expect(find.textContaining('实时动态'), findsWidgets);
    expect(find.textContaining('两个开关缺一不可'), findsOneWidget);
    expect(find.text('去设置'), findsOneWidget);

    await tester.tap(find.text('去设置'));
    await tester.pumpAndSettle();

    expect(display.calls, contains('openLiveUpdateSettings'));
  });

  testWidgets('不支持实况通知时不渲染该行', (tester) async {
    final display = FakeAndroidDisplay()..liveUpdateSupported = false;
    await pumpSection(tester, androidDisplay: display);

    expect(find.text('状态栏'), findsOneWidget);
    expect(find.text('实况通知'), findsNothing);
  });

  testWidgets('Android 悬浮窗关闭时隐藏子配置,开启后缩进展示触摸穿透与边缘吸附', (tester) async {
    final display = FakeAndroidDisplay()..overlayPermissionGranted = true;
    await pumpSection(tester, androidDisplay: display);

    expect(find.text('悬浮窗'), findsOneWidget);
    expect(find.byKey(const Key('android_overlay_sub_settings')), findsNothing);
    expect(find.text('触摸穿透'), findsNothing);
    expect(find.text('边缘吸附'), findsNothing);

    await tester.tap(find.text('悬浮窗'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('android_overlay_sub_settings')),
      findsOneWidget,
    );
    expect(find.text('触摸穿透'), findsOneWidget);
    expect(find.text('边缘吸附'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('触摸穿透')).dx,
      greaterThan(tester.getTopLeft(find.text('悬浮窗')).dx),
      reason: '子配置应相对主开关缩进显示',
    );
  });

  testWidgets('点击悬浮窗样式跳转按钮进入独立样式页且不误触开关', (tester) async {
    final display = FakeAndroidDisplay()..overlayPermissionGranted = true;
    final viewModel = await pumpSection(tester, androidDisplay: display);

    final styleButton = find.byKey(const Key('open_overlay_style_button'));
    expect(styleButton, findsOneWidget);

    await tester.tap(styleButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byKey(const Key('overlay_style_page')), findsOneWidget);
    expect(viewModel.androidOverlayEnabled, isFalse);
  });
}
