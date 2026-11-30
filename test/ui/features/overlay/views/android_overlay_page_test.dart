import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pulse_sight/domain/models/overlay_style.dart';
import 'package:pulse_sight/ui/features/overlay/view_models/overlay_view_model.dart';
import 'package:pulse_sight/ui/features/overlay/views/android_overlay_page.dart';

void main() {
  group('AndroidOverlayPage 消息处理', () {
    test('收到 overlay_position 回传消息时不重置心率与连接态', () {
      final viewModel = OverlayViewModel();
      addTearDown(viewModel.dispose);

      AndroidOverlayPage.applyOverlayMessage(viewModel, {
        'bpm': 78,
        'status': 'connected',
      });
      expect(viewModel.bpm, 78);
      expect(viewModel.connected, isTrue);
      expect(viewModel.history.values, [78]);

      // 拖动松手或边缘吸附结束时原生插件回传的位置消息也会经共享通道到达。
      AndroidOverlayPage.applyOverlayMessage(viewModel, {
        'type': 'overlay_position',
        'x': 12.0,
        'y': 34.0,
      });

      expect(viewModel.bpm, 78);
      expect(viewModel.connected, isTrue);
      expect(viewModel.history.values, [78]);
    });

    test('仅包含 style 的消息只更新样式且不影响心率与连接态', () {
      final viewModel = OverlayViewModel();
      addTearDown(viewModel.dispose);

      AndroidOverlayPage.applyOverlayMessage(viewModel, {
        'bpm': 82,
        'status': 'connected',
      });

      final nextStyle = OverlayStyle.defaults.copyWith(heartSize: 48);
      AndroidOverlayPage.applyOverlayMessage(viewModel, {
        'style': nextStyle.toJson(),
      });

      expect(viewModel.style.heartSize, 48);
      expect(viewModel.bpm, 82);
      expect(viewModel.connected, isTrue);
    });

    test('真实断连消息仍将连接态与心率复位', () {
      final viewModel = OverlayViewModel();
      addTearDown(viewModel.dispose);

      AndroidOverlayPage.applyOverlayMessage(viewModel, {
        'bpm': 72,
        'status': 'connected',
      });
      AndroidOverlayPage.applyOverlayMessage(viewModel, {
        'bpm': null,
        'status': 'disconnected',
      });

      expect(viewModel.connected, isFalse);
      expect(viewModel.bpm, isNull);
    });

    testWidgets('AndroidOverlayPage 正常渲染不崩溃', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: AndroidOverlayPage()));
      expect(tester.takeException(), isNull);
      expect(find.text('--'), findsOneWidget);
    });
  });
}
