import 'package:flutter/foundation.dart';

@immutable
class OverlayPosition {
  final double x;
  final double y;

  const OverlayPosition(this.x, this.y);

  factory OverlayPosition.fromMap(Map<Object?, Object?>? map) =>
      OverlayPosition(
        (map?['x'] as num?)?.toDouble() ?? 0,
        (map?['y'] as num?)?.toDouble() ?? 0,
      );

  Map<String, dynamic> toMap() =>
      <String, dynamic>{'x': x.round(), 'y': y.round()};

  @override
  String toString() {
    return 'OverlayPosition{x=$x, y=$y}';
  }
}

/// [PulseSight 补丁] 悬浮窗位置及方向/用户拖动状态。
@immutable
class OverlayPositionState {
  final OverlayPosition position;
  final bool isLandscape;
  final bool isUserPositioned;

  const OverlayPositionState({
    required this.position,
    required this.isLandscape,
    required this.isUserPositioned,
  });

  factory OverlayPositionState.fromMap(Map<Object?, Object?> map) =>
      OverlayPositionState(
        position: OverlayPosition.fromMap(map),
        isLandscape: map['isLandscape'] == true,
        isUserPositioned: map['isUserPositioned'] != false,
      );
}
