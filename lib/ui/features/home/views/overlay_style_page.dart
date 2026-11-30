import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_dimens.dart';
import '../view_models/home_view_model.dart';
import 'sections/overlay_style_section.dart';

/// 悬浮窗样式配置页(窄布局 / 移动端独立页面)。
///
/// 由显示端「悬浮窗」开关行的跳转按钮进入;桌面端则通过左侧导航切换到
/// 「悬浮窗样式」面板(见 `home_view.dart`)。
class OverlayStylePage extends StatelessWidget {
  /// 创建样式配置页;[viewModel] 由上层注入。
  const OverlayStylePage({super.key, required this.viewModel});

  final HomeViewModel viewModel;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const Key('overlay_style_page'),
      appBar: AppBar(titleSpacing: 0, title: const Text('悬浮窗样式')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.sm,
            AppSpacing.lg,
            AppSpacing.xxxl,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: homeNarrowMaxWidth),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
                child: OverlayStyleSection(viewModel: viewModel),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
