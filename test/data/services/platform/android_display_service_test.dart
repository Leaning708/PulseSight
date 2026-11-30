import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pulse_sight/data/repositories/heart_rate_repository.dart';
import 'package:pulse_sight/data/services/platform/android_display_service.dart';
import 'package:pulse_sight/domain/models/overlay_style.dart';

import 'home_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const statusBarChannel = MethodChannel('pulsesight/status_bar');
  const liveUpdateChannel = MethodChannel('pulsesight/live_update');
  const overlayChannel = MethodChannel('x-slayer/overlay_channel');

  late List<MethodCall> calls;
  late bool supported;
  late bool promoted;
  late bool notificationGranted;
  late FakeHeartRateSource source;
  late HeartRateRepository repository;
  late AndroidDisplayService display;

  TestDefaultBinaryMessenger messenger() =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    calls = <MethodCall>[];
    supported = true;
    promoted = true;
    notificationGranted = true;

    messenger().setMockMethodCallHandler(statusBarChannel, (call) async {
      calls.add(call);
      if (call.method == 'requestPermission') return notificationGranted;
      return null;
    });
    messenger().setMockMethodCallHandler(liveUpdateChannel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'isSupported':
          return supported;
        case 'canPostPromotedNotifications':
          return promoted;
      }
      return null;
    });

    source = FakeHeartRateSource();
    repository = HeartRateRepository(source: source);
    // 极短的节流 / 连接窗口:测试不必等待真实的秒级时间。
    display = AndroidDisplayService(
      repository: repository,
      liveUpdateMinInterval: const Duration(milliseconds: 200),
      liveUpdateConnectingGrace: const Duration(milliseconds: 50),
    );
  });

  tearDown(() {
    display.dispose();
    repository.dispose();
    source.dispose();
    messenger().setMockMethodCallHandler(statusBarChannel, null);
    messenger().setMockMethodCallHandler(liveUpdateChannel, null);
  });

  List<MethodCall> updates() =>
      calls.where((call) => call.method == 'update').toList();

  Map<Object?, Object?> argsOf(MethodCall call) =>
      call.arguments as Map<Object?, Object?>;

  test('开启时校验权限,未连接不发布空胶囊', () async {
    final result = await display.setLiveUpdateEnabled(true);

    expect(result, LiveUpdateEnableResult.enabled);
    expect(
      calls.map((call) => call.method),
      containsAll(<String>[
        'isSupported',
        'requestPermission',
        'canPostPromotedNotifications',
      ]),
    );
    // 未连接时直接撤销,不保留「--」空胶囊。
    expect(calls.last.method, 'cancel');
    expect(updates(), isEmpty);
  });

  test('连接后推送心率,断开后撤销胶囊', () async {
    await display.setLiveUpdateEnabled(true);

    source.emitBpm(78);
    await pumpEventQueue();

    expect(updates(), isNotEmpty);
    expect(argsOf(updates().last)['bpm'], 78);
    expect(argsOf(updates().last)['status'], 'connected');

    await source.disconnect();
    await pumpEventQueue();

    expect(calls.last.method, 'cancel');
  });

  test('高频心率在节流窗口内合并为一次推送', () async {
    await display.setLiveUpdateEnabled(true);
    source.emitBpm(70);
    await pumpEventQueue();
    final initial = updates().length;

    // 只推读数、不再重复发连接事件,验证纯心率刷新被节流合并。
    source.emitReading(71);
    source.emitReading(72);
    source.emitReading(73);
    await pumpEventQueue();

    expect(updates().length, initial, reason: '窗口内的连续变化应被合并');

    await Future<void>.delayed(const Duration(milliseconds: 260));

    expect(updates().length, initial + 1);
    expect(argsOf(updates().last)['bpm'], 73);
  });

  test('系统不支持时返回 unsupported 且不请求权限', () async {
    supported = false;

    final result = await display.setLiveUpdateEnabled(true);

    expect(result, LiveUpdateEnableResult.unsupported);
    expect(updates(), isEmpty);
    expect(
      calls.map((call) => call.method),
      isNot(contains('requestPermission')),
    );
  });

  test('未授予通知权限时返回 notificationPermissionDenied', () async {
    notificationGranted = false;

    final result = await display.setLiveUpdateEnabled(true);

    expect(result, LiveUpdateEnableResult.notificationPermissionDenied);
    expect(updates(), isEmpty);
  });

  test('系统未允许提升时返回 promotionPermissionRequired', () async {
    promoted = false;

    final result = await display.setLiveUpdateEnabled(true);

    expect(result, LiveUpdateEnableResult.promotionPermissionRequired);
    expect(updates(), isEmpty);
  });

  test('关闭时下发 setEnabled(false)', () async {
    await display.setLiveUpdateEnabled(true);

    final result = await display.setLiveUpdateEnabled(false);

    expect(result, LiveUpdateEnableResult.enabled);
    expect(calls.last.method, 'setEnabled');
    expect(calls.last.arguments, false);
  });

  test('原生回调划掉后停止转发并通知上层', () async {
    await display.setLiveUpdateEnabled(true);
    var dismissed = 0;
    final subscription = display.liveUpdateDismissedStream.listen(
      (_) => dismissed++,
    );
    addTearDown(subscription.cancel);

    await messenger().handlePlatformMessage(
      'pulsesight/live_update',
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('onDismissed'),
      ),
      (_) {},
    );
    await pumpEventQueue();

    expect(dismissed, 1);

    // 划掉后不再转发心率(用户已明确关闭)。
    final before = calls.length;
    source.emitBpm(90);
    await pumpEventQueue();
    expect(calls.length, before);
  });

  test(
    'setStyle 尺寸变化时通过主通道下发逻辑 dp 的 resizeOverlay,showOverlay 复用最新尺寸',
    () async {
      final overlayCalls = <MethodCall>[];
      messenger().setMockMethodCallHandler(overlayChannel, (call) async {
        overlayCalls.add(call);
        return true;
      });
      addTearDown(
        () => messenger().setMockMethodCallHandler(overlayChannel, null),
      );

      await display.setStyle(
        OverlayStyle.defaults.copyWith(
          backgroundWidth: 60,
          backgroundHeight: 40,
        ),
      );

      final resizeCalls = overlayCalls
          .where((c) => c.method == 'resizeOverlay')
          .toList();
      expect(resizeCalls, hasLength(1));
      expect(resizeCalls.single.arguments, {
        'width': 60,
        'height': 40,
        'enableDrag': true,
      });

      await display.showOverlay();
      // 消除 showOverlay 内部 800ms 延迟唤醒定时器,避免测试挂起。
      await Future<void>.delayed(const Duration(milliseconds: 900));

      final showCalls = overlayCalls
          .where((c) => c.method == 'showOverlay')
          .toList();
      expect(showCalls, hasLength(1));
      final showArgs = showCalls.single.arguments as Map<Object?, Object?>;
      expect(showArgs['width'], greaterThan(0));
      expect(showArgs['height'], greaterThan(0));
      expect(
        (showArgs['width'] as int) / (showArgs['height'] as int),
        closeTo(60 / 40, 0.05),
      );
    },
  );

  test('重复开关悬浮窗调用 showOverlay/hideOverlay 不抛 Stream 重复监听异常', () async {
    messenger().setMockMethodCallHandler(overlayChannel, (call) async {
      if (call.method == 'getOverlayPosition') return null;
      return true;
    });
    addTearDown(
      () => messenger().setMockMethodCallHandler(overlayChannel, null),
    );

    await display.showOverlay();
    await display.hideOverlay();
    await display.showOverlay();
    await display.hideOverlay();
    await Future<void>.delayed(const Duration(milliseconds: 900));
  });

  test('hideOverlay 刷新用户拖动位置并按竖屏/横屏分开上报,忽略非用户拖动位置', () async {
    final portraitPositions = <Offset>[];
    final landscapePositions = <Offset>[];
    final subP = display.overlayPositionStream.listen(portraitPositions.add);
    final subL = display.overlayLandscapePositionStream.listen(
      landscapePositions.add,
    );
    addTearDown(() async {
      await subP.cancel();
      await subL.cancel();
      messenger().setMockMethodCallHandler(overlayChannel, null);
    });

    var currentPos = <Object?, Object?>{
      'x': 10.0,
      'y': 20.0,
      'isLandscape': false,
      'isUserPositioned': false,
    };
    messenger().setMockMethodCallHandler(overlayChannel, (call) async {
      if (call.method == 'getOverlayPosition') return currentPos;
      return true;
    });

    await display.showOverlay();
    await display.hideOverlay();
    expect(portraitPositions, isEmpty, reason: '未用户拖动过的位置不应持久化');
    expect(landscapePositions, isEmpty);

    // 用户在横屏拖动后立刻关闭,hideOverlay 应刷新并推送到横屏流。
    currentPos = {
      'x': 200.0,
      'y': -50.0,
      'isLandscape': true,
      'isUserPositioned': true,
    };
    await display.showOverlay();
    await display.hideOverlay();
    await pumpEventQueue();
    expect(portraitPositions, isEmpty);
    expect(landscapePositions, [const Offset(200, -50)]);

    await Future<void>.delayed(const Duration(milliseconds: 900));
  });
}
