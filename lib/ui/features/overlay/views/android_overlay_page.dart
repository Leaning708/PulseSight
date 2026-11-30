import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';

import '../../../../domain/models/overlay_style.dart';
import 'overlay_view.dart';
import '../view_models/overlay_view_model.dart';

/// Android 悬浮窗页面。
///
/// 运行于 flutter_overlay_window 启动的独立 isolate 中,
/// 通过 [FlutterOverlayWindow.overlayListener] 接收主应用推送的心率状态。
class AndroidOverlayPage extends StatefulWidget {
  /// 创建悬浮窗页面。
  const AndroidOverlayPage({super.key});

  /// 解析并应用来自悬浮窗共享通道的消息。
  ///
  /// 原生服务在拖动松手 / 吸附动画结束时也会经同一通道发送
  /// `{'type': 'overlay_position', ...}`,此类位置回传消息不含心率与
  /// 连接状态,必须忽略,避免把当前心率误重置为未连接。
  @visibleForTesting
  static void applyOverlayMessage(OverlayViewModel viewModel, dynamic message) {
    if (message is! Map) return;
    if (message['type'] == 'overlay_position') return;
    final styleJson = message['style'];
    if (styleJson is Map) {
      viewModel.setStyle(
        OverlayStyle.fromJson(Map<Object?, Object?>.from(styleJson)),
      );
    }
    if (message.containsKey('status') || message.containsKey('bpm')) {
      viewModel.update(
        bpm: message['bpm'] as int?,
        connected: message['status'] == 'connected',
      );
    }
  }

  @override
  State<AndroidOverlayPage> createState() => _AndroidOverlayPageState();
}

class _AndroidOverlayPageState extends State<AndroidOverlayPage> {
  final OverlayViewModel _viewModel = OverlayViewModel();

  StreamSubscription<dynamic>? _listenerSub;

  @override
  void initState() {
    super.initState();
    _listenerSub = FlutterOverlayWindow.overlayListener.listen(_onMessage);
  }

  @override
  void dispose() {
    _listenerSub?.cancel();
    _viewModel.dispose();
    super.dispose();
  }

  void _onMessage(dynamic message) {
    AndroidOverlayPage.applyOverlayMessage(_viewModel, message);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _viewModel,
      builder: (context, _) => Scaffold(
        backgroundColor: Colors.transparent,
        body: Center(
          child: OverlayView(
            bpm: _viewModel.bpm,
            connected: _viewModel.connected,
            style: _viewModel.style,
            history: _viewModel.history,
            outerPadding: EdgeInsets.zero,
          ),
        ),
      ),
    );
  }
}
