import 'dart:async';
import 'dart:ui' show Offset, PlatformDispatcher;

import 'package:flutter/services.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';

import '../../../domain/models/heart_rate_connection.dart';
import '../../../domain/models/heart_rate_mode.dart';
import '../../../domain/models/heart_rate_reading.dart';
import '../../../domain/models/overlay_style.dart';
import '../../repositories/heart_rate_repository.dart';

/// 开启 Android 16+ 实况通知(状态栏胶囊)的结果。
enum LiveUpdateEnableResult {
  /// 已成功开启或关闭。
  enabled,

  /// 当前系统不支持实况通知(Android 16 以下,或系统未提供提升能力)。
  unsupported,

  /// 未授予基础通知权限(`POST_NOTIFICATIONS`)。
  notificationPermissionDenied,

  /// 系统设置里关闭了该应用的实况通知(`POST_PROMOTED_NOTIFICATIONS`)。
  promotionPermissionRequired,
}

/// Android 显示端(悬浮窗 + 状态栏持续通知)接口,便于 ViewModel 测试时替换。
abstract interface class AndroidDisplay {
  /// 确保悬浮窗权限已授予;跳转系统设置后返回是否已授权。
  Future<bool> ensureOverlayPermission();

  /// 显示心率悬浮窗并开始转发数据。
  ///
  /// [position] 为竖屏恢复的上次位置(逻辑像素),[landscapePosition] 为横屏
  /// 恢复的上次位置(逻辑像素),null 用系统默认位置或按比例映射;
  /// [touchPassthrough]、[edgeSnap] 为显示时生效的交互选项。
  Future<void> showOverlay({
    Offset? position,
    Offset? landscapePosition,
    bool touchPassthrough = false,
    bool edgeSnap = true,
  });

  /// 关闭心率悬浮窗。
  Future<void> hideOverlay();

  /// 开关悬浮窗触摸穿透(开启后触摸作用于下层应用,悬浮窗不可拖动)。
  Future<void> setTouchPassthrough(bool enabled);

  /// 开关拖动结束后的左右边缘吸附。
  Future<void> setEdgeSnap(bool enabled);

  /// 悬浮窗竖屏位置回传流(逻辑像素);拖动与吸附结束各回传一次。
  Stream<Offset> get overlayPositionStream;

  /// 悬浮窗横屏位置回传流(逻辑像素);拖动与吸附结束各回传一次。
  Stream<Offset> get overlayLandscapePositionStream;

  /// 开关状态栏心率通知;开启失败(未授予通知权限)时返回 false。
  Future<bool> setStatusBarEnabled(bool enabled);

  /// 当前设备是否支持 Android 16+ 实况通知(状态栏胶囊)。
  Future<bool> isLiveUpdateSupported();

  /// 开关 Android 16+ 实况通知;失败原因见返回值。
  Future<LiveUpdateEnableResult> setLiveUpdateEnabled(bool enabled);

  /// 跳转系统「实况通知」设置页。
  Future<void> openLiveUpdateSettings();

  /// 用户手动划掉实况通知时触发,便于上层把开关复位并落盘。
  Stream<void> get liveUpdateDismissedStream;

  /// 推送悬浮窗显示样式。
  Future<void> setStyle(OverlayStyle style);

  /// 释放资源。
  void dispose();
}

/// Android 显示端服务。
///
/// 悬浮窗:经 [FlutterOverlayWindow.showOverlay] 启动独立 isolate 的
/// 悬浮窗引擎,数据用 [FlutterOverlayWindow.shareData] 推送;
/// 状态栏:经 `pulsesight/status_bar` MethodChannel 驱动原生持续通知;
/// 实况通知:经 `pulsesight/live_update` MethodChannel 驱动 Android 16+
/// 状态栏胶囊(仅连接期间显示)。
class AndroidDisplayService implements AndroidDisplay {
  /// 创建服务;[repository] 为心率数据来源。
  ///
  /// [liveUpdateMinInterval] 为实况通知的刷新节流间隔,
  /// [liveUpdateConnectingGrace] 为「正在连接」状态的展示上限;
  /// 两者可注入极短值,便于测试无需等待真实时间。
  AndroidDisplayService({
    required this._repository,
    this.liveUpdateMinInterval = const Duration(milliseconds: 1000),
    this.liveUpdateConnectingGrace = const Duration(seconds: 5),
  }) {
    _liveUpdateChannel.setMethodCallHandler(_handleLiveUpdateCall);
  }

  final HeartRateRepository _repository;

  /// 实况通知高频心率刷新的节流间隔,避免触发系统通知限流。
  final Duration liveUpdateMinInterval;

  /// 「正在连接」状态最多展示多久;超时仍未连上就撤掉胶囊,
  /// 避免状态栏长期挂着无意义的空胶囊。
  final Duration liveUpdateConnectingGrace;

  /// 悬浮窗当前的位置 / 穿透 / 吸附状态。
  ///
  /// 窗口可能尚未创建或已关闭,这两项用来记住「下次显示时该用什么」。
  Offset? _position;
  Offset? _landscapePosition;
  bool _touchPassthrough = false;
  bool _edgeSnap = true;

  final StreamController<Offset> _positionController =
      StreamController<Offset>.broadcast();
  final StreamController<Offset> _landscapePositionController =
      StreamController<Offset>.broadcast();
  StreamSubscription<dynamic>? _overlayMessageSub;

  /// 位置轮询定时器:显示期间定期读回窗口位置。
  Timer? _positionPollTimer;

  /// 上一次上报的竖/横屏位置,用于去重(避免每轮都重复落盘)。
  Offset? _lastReportedPosition;
  Offset? _lastReportedLandscapePosition;

  static const MethodChannel _statusBarChannel = MethodChannel(
    'pulsesight/status_bar',
  );

  static const MethodChannel _liveUpdateChannel = MethodChannel(
    'pulsesight/live_update',
  );

  final StreamController<void> _liveUpdateDismissedController =
      StreamController<void>.broadcast();

  /// 实况通知(Android 16 Live Updates)转发器。
  late final _LiveForwarder _liveUpdateForwarder = _LiveForwarder(
    repository: _repository,
    channel: _liveUpdateChannel,
    minInterval: liveUpdateMinInterval,
    connectingGrace: liveUpdateConnectingGrace,
  );

  /// 悬浮窗初始尺寸(逻辑像素)。
  ///
  /// 取样式默认背景板尺寸,不另写一份数字:实际尺寸随 [setStyle] 下发
  /// 的样式变化,这里只负责「先按默认大小把窗口开出来」。
  static const Size overlaySize = Size(
    OverlayStyle.defaultBackgroundWidth,
    OverlayStyle.defaultBackgroundHeight,
  );

  /// 悬浮窗引擎启动后的初始推送重试间隔。
  static const List<int> _initialOverlayPushDelaysMs = [500, 1200, 2500, 4000];

  StreamSubscription<HeartRateReading>? _overlayReadingsSub;
  StreamSubscription<HeartRateConnection>? _overlayConnectionSub;
  StreamSubscription<HeartRateReading>? _statusReadingsSub;
  StreamSubscription<HeartRateConnection>? _statusConnectionSub;
  final List<Timer> _initialOverlayPushTimers = [];

  int? _lastBpm;
  HeartRateConnection _lastStatus = HeartRateConnection.disconnected;
  OverlayStyle _lastStyle = OverlayStyle.defaults;

  @override
  Future<void> setStyle(OverlayStyle style) async {
    if (_lastStyle == style) return;
    final sizeChanged =
        _lastStyle.backgroundWidth != style.backgroundWidth ||
        _lastStyle.backgroundHeight != style.backgroundHeight;
    _lastStyle = style;
    _shareOverlayState();
    if (sizeChanged) {
      // 背景板尺寸变化时同步调整悬浮窗窗口大小(原生 resizeOverlay 接收逻辑 dp)。
      try {
        await FlutterOverlayWindow.resizeOverlay(
          style.backgroundWidth.round(),
          style.backgroundHeight.round(),
          true,
        );
      } on Exception {
        // 悬浮窗未显示,忽略。
      }
    }
  }

  @override
  Future<bool> ensureOverlayPermission() async {
    if (await FlutterOverlayWindow.isPermissionGranted()) return true;
    await FlutterOverlayWindow.requestPermission();
    return FlutterOverlayWindow.isPermissionGranted();
  }

  @override
  Stream<Offset> get overlayPositionStream => _positionController.stream;

  @override
  Stream<Offset> get overlayLandscapePositionStream =>
      _landscapePositionController.stream;

  @override
  Future<void> setTouchPassthrough(bool enabled) async {
    _touchPassthrough = enabled;
    try {
      await FlutterOverlayWindow.updateFlag(
        enabled ? OverlayFlag.clickThrough : OverlayFlag.defaultFlag,
      );
    } on Exception {
      // 悬浮窗未显示时无窗口可更新,忽略;下次显示时会带上该状态。
    }
  }

  @override
  Future<void> setEdgeSnap(bool enabled) async {
    _edgeSnap = enabled;
    try {
      await FlutterOverlayWindow.setPositionGravity(
        enabled ? PositionGravity.auto : PositionGravity.none,
      );
    } on Exception {
      // 同上:窗口不存在时忽略,显示时会带入。
    }
  }

  @override
  Future<void> showOverlay({
    Offset? position,
    Offset? landscapePosition,
    bool touchPassthrough = false,
    bool edgeSnap = true,
  }) async {
    _position = position;
    _landscapePosition = landscapePosition;
    _touchPassthrough = touchPassthrough;
    _edgeSnap = edgeSnap;
    // showOverlay 的尺寸单位是物理像素,需按主窗口 DPR 从逻辑像素换算。
    final view = PlatformDispatcher.instance.views.first;
    final dpr = view.devicePixelRatio;
    final isLandscape = view.physicalSize.width > view.physicalSize.height;
    final widthPx = (_lastStyle.backgroundWidth * dpr).round();
    final heightPx = (_lastStyle.backgroundHeight * dpr).round();
    // 位置是「相对窗口 gravitiy(居中)的偏移」,单位逻辑像素,允许为负值,
    // 因此不在 Dart 侧夹取(会把贴左边缘的负偏移压成 0);越界由原生
    // clampParamsToScreen 按当前方向处理(见补丁说明)。
    final startPosition = isLandscape ? _landscapePosition : _position;
    final altPosition = isLandscape ? _position : _landscapePosition;
    await FlutterOverlayWindow.showOverlay(
      height: heightPx,
      width: widthPx,
      enableDrag: true,
      positionGravity: _edgeSnap ? PositionGravity.auto : PositionGravity.none,
      flag: _touchPassthrough
          ? OverlayFlag.clickThrough
          : OverlayFlag.defaultFlag,
      // 恢复上次位置;首次显示沿用系统默认位置。
      startPosition: startPosition == null
          ? null
          : OverlayPosition(startPosition.dx, startPosition.dy),
      altPosition: altPosition == null
          ? null
          : OverlayPosition(altPosition.dx, altPosition.dy),
      overlayTitle: 'PulseSight 心率悬浮窗',
      visibility: NotificationVisibility.visibilitySecret,
    );
    _listenOverlayPosition();
    _startPositionPolling();
    _startOverlayForwarding();
    _scheduleInitialOverlayPush();

    // 已知竞态:主应用切后台的瞬间启动服务,FlutterView 可能停留在
    // 零尺寸(渲染空白且不响应触摸);延迟用 resizeOverlay 触发一次
    // 重布局将其唤醒(原生 resizeOverlay 单位为逻辑 dp)。
    Future.delayed(const Duration(milliseconds: 800), () async {
      try {
        await FlutterOverlayWindow.resizeOverlay(
          _lastStyle.backgroundWidth.round(),
          _lastStyle.backgroundHeight.round(),
          true,
        );
      } on Exception {
        // 悬浮窗已被用户关闭,忽略。
      }
    });
  }

  @override
  Future<void> hideOverlay() async {
    // 关闭前先刷一次当前位置,避免刚拖动完不足一个轮询周期就关闭导致丢位置。
    await _pollOverlayPosition();
    _stopPositionPolling();
    _stopOverlayForwarding();
    await FlutterOverlayWindow.closeOverlay();
  }

  /// 开始轮询悬浮窗位置。
  ///
  /// 插件把「窗口位置」放在悬浮窗服务里,原生推送给 Dart 的消息会落到悬浮窗
  /// 引擎(插件的 messenger 是单例,被后启动的悬浮窗引擎覆盖),主界面收不到。
  /// 这里改成主界面主动读取:显示期间定期 [FlutterOverlayWindow.getOverlayPositionState],
  /// 位置变化才上报,拖动松手后最多 1 个轮询周期即可落盘。
  void _startPositionPolling() {
    _stopPositionPolling();
    _lastReportedPosition = null;
    _lastReportedLandscapePosition = null;
    _positionPollTimer = Timer.periodic(
      const Duration(milliseconds: 1200),
      (_) => unawaited(_pollOverlayPosition()),
    );
  }

  void _stopPositionPolling() {
    _positionPollTimer?.cancel();
    _positionPollTimer = null;
  }

  Future<void> _pollOverlayPosition() async {
    try {
      final state = await FlutterOverlayWindow.getOverlayPositionState();
      if (state == null || !state.isUserPositioned) return;
      final current = Offset(state.position.x, state.position.y);
      final last = state.isLandscape
          ? _lastReportedLandscapePosition
          : _lastReportedPosition;
      // 亚像素抖动忽略,避免无谓落盘。
      if (last != null && (current - last).distanceSquared < 1.0) {
        return;
      }
      if (state.isLandscape) {
        _lastReportedLandscapePosition = current;
        _landscapePositionController.add(current);
      } else {
        _lastReportedPosition = current;
        _positionController.add(current);
      }
    } on Exception {
      // 悬浮窗已关闭,忽略。
    }
  }

  /// 监听悬浮窗回传的位置,转成逻辑像素流。
  ///
  /// 插件在拖动结束与吸附动画结束时各发一次 `overlay_position`,
  /// 这里只负责转发,持久化由上层决定。
  void _listenOverlayPosition() {
    if (_overlayMessageSub != null) return;
    _overlayMessageSub = FlutterOverlayWindow.overlayListener.listen((message) {
      if (message is! Map) return;
      if (message['type'] != 'overlay_position') return;
      if (message['isUserPositioned'] == false) return;
      final x = message['x'];
      final y = message['y'];
      if (x is num && y is num) {
        final isLandscape = message['isLandscape'] == true;
        final pos = Offset(x.toDouble(), y.toDouble());
        if (isLandscape) {
          _lastReportedLandscapePosition = pos;
          _landscapePositionController.add(pos);
        } else {
          _lastReportedPosition = pos;
          _positionController.add(pos);
        }
      }
    });
  }

  @override
  Future<bool> setStatusBarEnabled(bool enabled) async {
    if (enabled) {
      final granted = await _statusBarChannel.invokeMethod<bool>(
        'requestPermission',
      );
      if (granted != true) return false;
      _startStatusBarForwarding();
      await _pushStatusBar();
    } else {
      _stopStatusBarForwarding();
      await _statusBarChannel.invokeMethod<void>('setEnabled', false);
    }
    return true;
  }

  @override
  Stream<void> get liveUpdateDismissedStream =>
      _liveUpdateDismissedController.stream;

  @override
  Future<bool> isLiveUpdateSupported() async {
    try {
      return await _liveUpdateChannel.invokeMethod<bool>('isSupported') ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<LiveUpdateEnableResult> setLiveUpdateEnabled(bool enabled) async {
    if (!enabled) {
      _liveUpdateForwarder.stop();
      try {
        await _liveUpdateChannel.invokeMethod<void>('setEnabled', false);
      } on PlatformException {
        // 原生端异常不影响开关关闭。
      }
      return LiveUpdateEnableResult.enabled;
    }

    if (!await isLiveUpdateSupported()) {
      return LiveUpdateEnableResult.unsupported;
    }

    // 复用状态栏那套通知权限请求,避免两处各弹一次系统授权框。
    final notificationGranted = await _statusBarChannel.invokeMethod<bool>(
      'requestPermission',
    );
    if (notificationGranted != true) {
      return LiveUpdateEnableResult.notificationPermissionDenied;
    }

    final promotedGranted =
        await _liveUpdateChannel.invokeMethod<bool>(
          'canPostPromotedNotifications',
        ) ??
        false;
    if (!promotedGranted) {
      return LiveUpdateEnableResult.promotionPermissionRequired;
    }

    _liveUpdateForwarder.start();
    await _liveUpdateForwarder.push(force: true);
    return LiveUpdateEnableResult.enabled;
  }

  @override
  Future<void> openLiveUpdateSettings() async {
    try {
      await _liveUpdateChannel.invokeMethod<void>('openSettings');
    } on PlatformException {
      // 设备缺少对应设置页时忽略。
    }
  }

  Future<dynamic> _handleLiveUpdateCall(MethodCall call) async {
    if (call.method == 'onDismissed') {
      // 用户手动划掉胶囊:停止转发,由上层把开关复位并落盘。
      _liveUpdateForwarder.stop();
      if (!_liveUpdateDismissedController.isClosed) {
        _liveUpdateDismissedController.add(null);
      }
    }
    return null;
  }

  @override
  void dispose() {
    _stopPositionPolling();
    _stopOverlayForwarding();
    _stopStatusBarForwarding();
    _liveUpdateForwarder.stop();
    _overlayMessageSub?.cancel();
    _overlayMessageSub = null;
    _positionController.close();
    _landscapePositionController.close();
    _liveUpdateChannel.setMethodCallHandler(null);
    _liveUpdateDismissedController.close();
  }

  void _startOverlayForwarding() {
    _stopOverlayForwarding();
    _lastStatus = _repository.status;
    _lastBpm = _lastStatus == HeartRateConnection.connected
        ? _repository.currentBpm
        : null;
    _overlayReadingsSub = _repository.readings.listen((reading) {
      _lastBpm = reading.bpm;
      _lastStatus = HeartRateConnection.connected;
      _shareOverlayState();
    });
    _overlayConnectionSub = _repository.connection.listen((status) {
      _lastStatus = status;
      if (status != HeartRateConnection.connected) _lastBpm = null;
      _shareOverlayState();
    });
  }

  void _stopOverlayForwarding() {
    _overlayReadingsSub?.cancel();
    _overlayReadingsSub = null;
    _overlayConnectionSub?.cancel();
    _overlayConnectionSub = null;
    for (final timer in _initialOverlayPushTimers) {
      timer.cancel();
    }
    _initialOverlayPushTimers.clear();
  }

  /// 悬浮窗引擎启动需数秒,按固定间隔重试推送直至引擎就绪。
  void _scheduleInitialOverlayPush() {
    for (final delay in _initialOverlayPushDelaysMs) {
      _initialOverlayPushTimers.add(
        Timer(Duration(milliseconds: delay), _shareOverlayState),
      );
    }
  }

  Future<void> _shareOverlayState() async {
    try {
      await FlutterOverlayWindow.shareData({
        'bpm': _lastBpm,
        'status': _lastStatus.name,
        'style': _lastStyle.toJson(),
      });
    } on Exception {
      // 悬浮窗引擎尚未就绪或已关闭,忽略。
    }
  }

  void _startStatusBarForwarding() {
    _stopStatusBarForwarding();
    _lastStatus = _repository.status;
    _lastBpm = _lastStatus == HeartRateConnection.connected
        ? _repository.currentBpm
        : null;
    _statusReadingsSub = _repository.readings.listen((reading) {
      _lastBpm = reading.bpm;
      _lastStatus = HeartRateConnection.connected;
      _pushStatusBar();
    });
    _statusConnectionSub = _repository.connection.listen((status) {
      _lastStatus = status;
      if (status != HeartRateConnection.connected) _lastBpm = null;
      _pushStatusBar();
    });
  }

  void _stopStatusBarForwarding() {
    _statusReadingsSub?.cancel();
    _statusReadingsSub = null;
    _statusConnectionSub?.cancel();
    _statusConnectionSub = null;
  }

  Future<void> _pushStatusBar() async {
    try {
      await _statusBarChannel.invokeMethod<void>('update', {
        'bpm': _lastBpm,
        'status': _lastStatus.name,
      });
    } on PlatformException {
      // 原生端异常(如通知权限被收回),忽略;开关流程会重新请求权限。
    }
  }
}

/// 把心率快照按节流推送到一条 MethodChannel 的转发器。
///
/// 目前只有「实况通知」一个消费者;抽成独立类是为了让发布策略
/// (连接期间才发布、断开即撤、连接中超时撤销)与通道细节分开。
class _LiveForwarder {
  _LiveForwarder({
    required this.repository,
    required this.channel,
    required this.minInterval,
    required this.connectingGrace,
  });

  final HeartRateRepository repository;
  final MethodChannel channel;
  final Duration minInterval;
  final Duration connectingGrace;

  StreamSubscription<HeartRateReading>? _readingsSub;
  StreamSubscription<HeartRateConnection>? _connectionSub;
  Timer? _throttleTimer;
  Timer? _connectingTimer;
  DateTime? _lastPushAt;
  bool _pendingPush = false;
  bool _running = false;

  int? _bpm;
  HeartRateConnection _status = HeartRateConnection.disconnected;

  int? _sentBpm;
  HeartRateConnection? _sentStatus;
  String? _sentDeviceName;
  bool? _sentSimulated;

  /// 开始监听心率并转发。
  void start() {
    stop();
    _running = true;
    _status = repository.status;
    _bpm = _status == HeartRateConnection.connected
        ? repository.currentBpm
        : null;
    if (_status == HeartRateConnection.connecting) _armConnectingGrace();
    _readingsSub = repository.readings.listen((reading) {
      _bpm = reading.bpm;
      _status = HeartRateConnection.connected;
      _schedulePush();
    });
    _connectionSub = repository.connection.listen(_onConnectionChanged);
  }

  /// 停止监听并清空去重快照。
  void stop() {
    _running = false;
    _readingsSub?.cancel();
    _readingsSub = null;
    _connectionSub?.cancel();
    _connectionSub = null;
    _throttleTimer?.cancel();
    _throttleTimer = null;
    _connectingTimer?.cancel();
    _connectingTimer = null;
    _pendingPush = false;
    _lastPushAt = null;
    _sentBpm = null;
    _sentStatus = null;
    _sentDeviceName = null;
    _sentSimulated = null;
  }

  /// 连接状态变化:立即同步,不等待节流窗口。
  void _onConnectionChanged(HeartRateConnection status) {
    _status = status;
    _connectingTimer?.cancel();
    _connectingTimer = null;
    switch (status) {
      case HeartRateConnection.connected:
        _bpm = repository.currentBpm;
      case HeartRateConnection.connecting:
        _bpm = null;
        _armConnectingGrace();
      case HeartRateConnection.disconnected:
        _bpm = null;
    }
    unawaited(push(force: true));
  }

  /// 只给「正在连接」一个短展示窗口,超时仍未连上就撤掉。
  void _armConnectingGrace() {
    _connectingTimer?.cancel();
    _connectingTimer = Timer(connectingGrace, () {
      _connectingTimer = null;
      _sentBpm = null;
      _sentStatus = null;
      unawaited(_cancelNotification());
    });
  }

  void _schedulePush() {
    final now = DateTime.now();
    final last = _lastPushAt;
    if (last == null || now.difference(last) >= minInterval) {
      unawaited(push());
      return;
    }
    _pendingPush = true;
    if (_throttleTimer != null) return;
    _throttleTimer = Timer(minInterval - now.difference(last), () {
      _throttleTimer = null;
      if (!_pendingPush) return;
      _pendingPush = false;
      unawaited(push());
    });
  }

  /// 推送一次快照;[force] 为 true 时跳过去重与节流。
  Future<void> push({bool force = false}) async {
    if (!_running) return;
    final status = _status;
    final bpm = status == HeartRateConnection.connected ? _bpm : null;
    final deviceName = repository.deviceScanner?.connectedDevice?.displayName;
    final isSimulated =
        repository.modeSource?.mode == HeartRateMode.simulated ||
        (repository.modeSource == null && repository.scenarioSource != null);
    if (!force &&
        _sentBpm == bpm &&
        _sentStatus == status &&
        _sentDeviceName == deviceName &&
        _sentSimulated == isSimulated) {
      return;
    }
    _sentBpm = bpm;
    _sentStatus = status;
    _sentDeviceName = deviceName;
    _sentSimulated = isSimulated;
    _lastPushAt = DateTime.now();

    // 断开后不保留空胶囊/空岛:直接撤掉,重连时再重新发布。
    if (status == HeartRateConnection.disconnected) {
      await _cancelNotification();
      return;
    }
    try {
      await channel.invokeMethod<void>('update', {
        'bpm': bpm,
        'status': status.name,
        'deviceName': deviceName,
        'isSimulated': isSimulated,
      });
    } on PlatformException {
      // 权限被收回或通知被系统拦截时静默忽略。
    }
  }

  Future<void> _cancelNotification() async {
    _connectingTimer?.cancel();
    _connectingTimer = null;
    try {
      await channel.invokeMethod<void>('cancel');
    } on PlatformException {
      // 通知已不存在或权限被收回时忽略。
    }
  }
}
