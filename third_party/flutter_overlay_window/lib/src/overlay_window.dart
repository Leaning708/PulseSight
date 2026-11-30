import 'dart:async';
import 'dart:developer';

import 'package:flutter/services.dart';
import 'package:flutter_overlay_window/src/models/overlay_dismiss_config.dart';
import 'package:flutter_overlay_window/src/models/overlay_position.dart';
import 'package:flutter_overlay_window/src/overlay_config.dart';

class FlutterOverlayWindow {
  FlutterOverlayWindow._();

  /// [PulseSight 补丁] 使用 broadcast 流:主引擎每次开关悬浮窗都会重新订阅
  /// 位置回传流,单订阅 StreamController 在第二次 listen 时会抛
  /// `Bad state: Stream has already been listened to.`。
  static final StreamController _controller = StreamController.broadcast();
  static const MethodChannel _channel =
      MethodChannel("x-slayer/overlay_channel");
  static const MethodChannel _overlayChannel =
      MethodChannel("x-slayer/overlay");
  static const BasicMessageChannel _overlayMessageChannel =
      BasicMessageChannel("x-slayer/overlay_messenger", JSONMessageCodec());

  /// Open overLay content
  ///
  /// - Optional arguments:
  ///
  /// `height` the overlay height and default is [WindowSize.fullCover]
  ///
  /// `width` the overlay width and default is [WindowSize.matchParent]
  ///
  /// `alignment` the alignment postion on screen and default is [OverlayAlignment.center]
  ///
  /// `visibilitySecret` the detail displayed in notifications on the lock screen and default is [NotificationVisibility.visibilitySecret]
  ///
  /// `OverlayFlag` the overlay flag and default is [OverlayFlag.defaultFlag]
  ///
  /// `overlayTitle` the notification message and default is "overlay activated"
  ///
  /// `overlayContent` the notification message
  ///
  /// `enableDrag` to enable/disable dragging the overlay over the screen and default is "false"
  ///
  /// `positionGravity` the overlay postion after drag and default is [PositionGravity.none]
  ///
  /// `startPosition` the overlay start position and default is null
  ///
  /// `notificationIcon` the name of a drawable or mipmap resource in your app
  /// (e.g. `"ic_stat_overlay"` for `android/app/src/main/res/drawable/ic_stat_overlay.png`)
  /// used as the notification small icon. Defaults to the app launcher icon.
  ///
  /// `dismissConfig` enables drag-to-dismiss: a target appears at the bottom
  /// of the screen while dragging, and dropping the overlay on it closes the
  /// overlay. Requires `enableDrag`. Default is null (disabled). See
  /// [OverlayDismissConfig] for the available options.
  static Future<void> showOverlay({
    int height = WindowSize.fullCover,
    int width = WindowSize.matchParent,
    OverlayAlignment alignment = OverlayAlignment.center,
    NotificationVisibility visibility = NotificationVisibility.visibilitySecret,
    OverlayFlag flag = OverlayFlag.defaultFlag,
    String overlayTitle = "overlay activated",
    String? overlayContent,
    bool enableDrag = false,
    OverlayDismissConfig? dismissConfig,
    PositionGravity positionGravity = PositionGravity.none,
    OverlayPosition? startPosition,
    OverlayPosition? altPosition,
    String? notificationIcon,
  }) async {
    await _channel.invokeMethod(
      'showOverlay',
      {
        "height": height,
        "width": width,
        "alignment": alignment.name,
        "flag": flag.name,
        "overlayTitle": overlayTitle,
        "overlayContent": overlayContent,
        "enableDrag": enableDrag,
        "dismissConfig": dismissConfig?.toMap(),
        "notificationVisibility": visibility.name,
        "positionGravity": positionGravity.name,
        "startPosition": startPosition?.toMap(),
        "altPosition": altPosition?.toMap(),
        "notificationIcon": notificationIcon,
      },
    );
  }

  /// Update the foreground notification while the overlay is showing.
  ///
  /// Only the provided values are changed. `icon` follows the same rules as
  /// `notificationIcon` in [showOverlay].
  ///
  /// Returns `true` if the notification was updated, `false` if no overlay is active.
  static Future<bool> updateNotification({
    String? title,
    String? content,
    String? icon,
  }) async {
    final bool? res = await _channel.invokeMethod<bool>(
      'updateNotification',
      {"title": title, "content": content, "icon": icon},
    );
    return res ?? false;
  }

  /// Check if overlay permission is granted
  static Future<bool> isPermissionGranted() async {
    try {
      return await _channel.invokeMethod<bool>('checkPermission') ?? false;
    } on PlatformException catch (error) {
      log("$error");
      return Future.value(false);
    }
  }

  /// Request overlay permission
  /// it will open the overlay settings page and return `true` once the permission granted.
  static Future<bool?> requestPermission() async {
    try {
      return await _channel.invokeMethod<bool?>('requestPermission');
    } on PlatformException catch (error) {
      log("Error requestPermession: $error");
      rethrow;
    }
  }

  /// Closes overlay if open
  static Future<bool?> closeOverlay() async {
    final bool? _res = await _channel.invokeMethod('closeOverlay');
    return _res;
  }

  /// Broadcast data to and from overlay app
  static Future shareData(dynamic data) async {
    return await _overlayMessageChannel.send(data);
  }

  /// Streams message shared between overlay and main app
  static Stream<dynamic> get overlayListener {
    _overlayMessageChannel.setMessageHandler((message) async {
      _controller.add(message);
      return message;
    });
    return _controller.stream;
  }

  /// Update the overlay flag while the overlay in action
  ///
  /// [PulseSight 补丁] 上游用 `_overlayChannel`(x-slayer/overlay)发送,而该
  /// 通道只在悬浮窗引擎/服务侧注册,主界面调用会 MissingPluginException。
  /// 改走主引擎通道,由 Activity 侧插件转发给服务。
  static Future<bool?> updateFlag(OverlayFlag flag) async {
    final bool? _res = await _channel.invokeMethod<bool?>('updateFlag', {
      'flag': flag.name,
    });
    return _res;
  }

  /// Update the overlay size in the screen (width and height in logical dp,
  /// or [WindowSize.matchParent] / [WindowSize.fullCover]).
  ///
  /// [PulseSight 补丁] 与 `updateFlag` 同理:上游用 `_overlayChannel` 发送,
  /// 主界面调用会因未注册而抛出 MissingPluginException。改走主引擎通道
  /// 转发给服务侧实时调整窗口大小。
  static Future<bool?> resizeOverlay(
    int width,
    int height,
    bool enableDrag,
  ) async {
    final bool? _res = await _channel.invokeMethod<bool?>(
      'resizeOverlay',
      {
        'width': width,
        'height': height,
        'enableDrag': enableDrag,
      },
    );
    return _res;
  }

  /// Update the overlay position in the screen
  ///
  /// `position` the new position of the overlay
  ///
  /// `return` true if the position updated successfully
  static Future<bool?> moveOverlay(OverlayPosition position) async {
    final bool? _res = await _channel.invokeMethod<bool?>(
      'moveOverlay',
      position.toMap(),
    );
    return _res;
  }

  /// Update the position gravity used when a drag ends
  /// ([PositionGravity.auto] snaps to the nearest side, `none` keeps the
  /// dropped position).
  ///
  /// [PulseSight 补丁] 上游只能在 `showOverlay` 时指定吸附行为,这里补一个
  /// 运行时切换入口,供「边缘吸附」开关即时生效。
  static Future<bool> setPositionGravity(PositionGravity gravity) async {
    final bool? res = await _channel.invokeMethod<bool>(
      'setPositionGravity',
      {'positionGravity': gravity.name},
    );
    return res ?? false;
  }

  /// Get the current overlay position
  ///
  /// `return` the current overlay position
  static Future<OverlayPosition> getOverlayPosition() async {
    final Map<Object?, Object?>? _res = await _channel.invokeMethod(
      'getOverlayPosition',
    );
    return OverlayPosition.fromMap(_res);
  }

  /// [PulseSight 补丁] 读取悬浮窗当前位置与方向/用户拖动标记,供主界面按竖/横屏分开持久化。
  static Future<OverlayPositionState?> getOverlayPositionState() async {
    final Map<Object?, Object?>? res = await _channel.invokeMethod(
      'getOverlayPosition',
    );
    if (res == null) return null;
    return OverlayPositionState.fromMap(res);
  }

  /// Update the overlay position, size and drag in a single
  /// [WindowManager.updateViewLayout] call to avoid flicker.
  ///
  /// Cancels any ongoing tray snap animation before applying the update.
  static Future<bool?> updateOverlay({
    required int x,
    required int y,
    required int width,
    required int height,
    required bool enableDrag,
  }) async {
    final bool? res = await _channel.invokeMethod<bool?>(
      'updateOverlay',
      {
        'x': x,
        'y': y,
        'width': width,
        'height': height,
        'enableDrag': enableDrag,
      },
    );
    return res;
  }

  /// Get the screen size in dp.
  ///
  /// Returns the width and height as an [OverlayPosition].
  static Future<OverlayPosition> getScreenSize() async {
    final Map<Object?, Object?>? res = await _channel.invokeMethod(
      'getScreenSize',
    );
    return OverlayPosition(
      res?['width'] as double? ?? 0,
      res?['height'] as double? ?? 0,
    );
  }

  /// Check if the current overlay is active
  static Future<bool> isActive() async {
    final bool? _res = await _channel.invokeMethod<bool?>('isOverlayActive');
    return _res ?? false;
  }

  /// Show or hide the overlay window without stopping the overlay service.
  static Future<bool?> setOverlayVisible({required bool visible}) async {
    final bool? _res = await _channel.invokeMethod<bool?>(
      'setOverlayVisible',
      {'visible': visible},
    );
    return _res;
  }

  /// Dispose overlay stream
  static void disposeOverlayListener() {
    _controller.close();
  }
}
