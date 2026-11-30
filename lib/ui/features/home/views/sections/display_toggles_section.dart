import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../../../../../data/services/platform/android_display_service.dart';
import '../../../../core/theme/app_dimens.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/setting_row.dart';
import '../../view_models/home_view_model.dart';
import '../overlay_style_page.dart';

/// 显示端开关区内容:按平台能力渲染对应开关行(不含标题)。
class DisplayTogglesSection extends StatelessWidget {
  /// 创建显示端开关区;[viewModel] 由上层注入。
  ///
  /// [onOpenOverlayStyle] 缺省时跳转独立的 [OverlayStylePage](手机/窄布局);
  /// 桌面端可注入回调以直接切换右侧导航面板。
  const DisplayTogglesSection({
    super.key,
    required this.viewModel,
    this.onOpenOverlayStyle,
  });

  final HomeViewModel viewModel;

  /// 点击悬浮窗开关行的样式跳转按钮时触发。
  final VoidCallback? onOpenOverlayStyle;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[
      if (viewModel.supportsDesktopOverlay)
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SettingRow(
              icon: Icons.open_with,
              title: '桌面悬浮窗',
              subtitle: const Text('在桌面悬浮显示实时心率,关闭穿透后可拖动'),
              trailing: _overlayTrailing(
                context,
                value: viewModel.desktopOverlayEnabled,
                onChanged: (value) => viewModel.setDesktopOverlayEnabled(value),
              ),
            ),
            _SubSettingsGroup(
              key: const Key('desktop_overlay_sub_settings'),
              children: [
                SettingRow(
                  compact: true,
                  enabled: viewModel.desktopOverlayEnabled,
                  icon: Icons.mouse,
                  title: '鼠标穿透',
                  subtitle: const Text('开启后点击会穿透悬浮窗作用于下层内容'),
                  trailing: Switch(
                    value: viewModel.mousePassthroughEnabled,
                    onChanged: viewModel.desktopOverlayEnabled
                        ? (value) => viewModel.setMousePassthroughEnabled(value)
                        : null,
                  ),
                ),
              ],
            ),
          ],
        ),
      if (viewModel.supportsMenubar)
        SettingRow(
          icon: Icons.favorite_border,
          title: '菜单栏心率',
          subtitle: const Text('在系统菜单栏实时显示当前心率'),
          trailing: Switch(
            value: viewModel.menubarEnabled,
            onChanged: (value) => viewModel.setMenubarEnabled(value),
          ),
        ),
      if (viewModel.supportsAndroidDisplay) ...[
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SettingRow(
              icon: Icons.picture_in_picture_alt,
              title: '悬浮窗',
              onTap: () =>
                  _setAndroidOverlay(context, !viewModel.androidOverlayEnabled),
              subtitle: const Text('在其他应用上层悬浮显示实时心率,可拖动'),
              trailing: _overlayTrailing(
                context,
                value: viewModel.androidOverlayEnabled,
                onChanged: (value) => _setAndroidOverlay(context, value),
              ),
            ),
            // 触摸穿透与边缘吸附仅在悬浮窗开启时展示为缩进子配置,不与悬浮窗同级。
            AnimatedSize(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: viewModel.androidOverlayEnabled
                  ? _SubSettingsGroup(
                      key: const Key('android_overlay_sub_settings'),
                      children: [
                        // 手机端的「穿透」是手指触摸而非鼠标,故与桌面端的「鼠标穿透」分开命名。
                        SettingRow(
                          compact: true,
                          icon: Icons.touch_app_outlined,
                          title: '触摸穿透',
                          onTap: () =>
                              viewModel.setAndroidTouchPassthroughEnabled(
                                !viewModel.androidTouchPassthroughEnabled,
                              ),
                          subtitle: const Text('开启后触摸会穿透悬浮窗作用于下层内容'),
                          trailing: Switch(
                            value: viewModel.androidTouchPassthroughEnabled,
                            onChanged:
                                viewModel.setAndroidTouchPassthroughEnabled,
                          ),
                        ),
                        SettingRow(
                          compact: true,
                          icon: Icons.vertical_align_center,
                          title: '边缘吸附',
                          onTap: () => viewModel.setAndroidEdgeSnapEnabled(
                            !viewModel.androidEdgeSnapEnabled,
                          ),
                          subtitle: const Text('拖动松手后自动吸附到最近的左右边缘'),
                          trailing: Switch(
                            value: viewModel.androidEdgeSnapEnabled,
                            onChanged: viewModel.setAndroidEdgeSnapEnabled,
                          ),
                        ),
                      ],
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
        SettingRow(
          icon: Icons.notifications_active_outlined,
          title: '状态栏',
          onTap: () => _setStatusBar(context, !viewModel.statusBarEnabled),
          subtitle: const Text('通过持续通知展示当前心率'),
          trailing: Switch(
            value: viewModel.statusBarEnabled,
            onChanged: (value) => _setStatusBar(context, value),
          ),
        ),
        // 实况通知只在系统真正支持时出现(Android 16.1+ 或厂商回移植),
        // 不支持时不保留置灰行,避免给用户一个永远打不开的开关。
        if (viewModel.supportsAndroidLiveUpdate)
          SettingRow(
            icon: Icons.bolt_outlined,
            title: '实况通知',
            onTap: () => _setAndroidLiveUpdate(
              context,
              !viewModel.androidLiveUpdateEnabled,
            ),
            subtitle: const Text('连接期间在状态栏胶囊展示当前心率'),
            trailing: Switch(
              value: viewModel.androidLiveUpdateEnabled,
              onChanged: (value) => _setAndroidLiveUpdate(context, value),
            ),
          ),
      ],
      if (viewModel.supportsObsOverlay)
        SettingRow(
          icon: Icons.podcasts,
          title: 'OBS 浏览器源',
          onTap: () => _setObs(context, !viewModel.obsOverlayEnabled),
          subtitle: viewModel.obsOverlayEnabled
              ? _ObsUrlRow(url: viewModel.obsOverlayUrl)
              : const Text('在 OBS 中添加浏览器源即可录制显示,桌面不显示窗口'),
          trailing: Switch(
            value: viewModel.obsOverlayEnabled,
            onChanged: (value) => _setObs(context, value),
          ),
        ),
    ];
    // 条目之间插入细线分隔;卡片左右内边距由这里补齐,
    // 使分隔线与卡片边缘保持内缩对齐。
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      child: Column(
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const CardDivider(),
            rows[i],
          ],
        ],
      ),
    );
  }

  void _openOverlayStyle(BuildContext context) {
    final callback = onOpenOverlayStyle;
    if (callback != null) {
      callback();
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => OverlayStylePage(viewModel: viewModel),
      ),
    );
  }

  Widget _overlayTrailing(
    BuildContext context, {
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          container: true,
          child: IconButton(
            key: const Key('open_overlay_style_button'),
            visualDensity: VisualDensity.compact,
            tooltip: '悬浮窗样式',
            icon: Icon(Icons.tune_outlined, color: scheme.onSurfaceVariant),
            onPressed: () => _openOverlayStyle(context),
          ),
        ),
        const SizedBox(width: AppSpacing.xs),
        Switch(value: value, onChanged: onChanged),
      ],
    );
  }

  /// 开关 Android 悬浮窗;权限未授予时提示。
  Future<void> _setAndroidOverlay(BuildContext context, bool value) async {
    final ok = await viewModel.setAndroidOverlayEnabled(value);
    if (!ok && context.mounted) {
      _showSnackBar(context, '未授予悬浮窗权限,请在系统设置中开启');
    }
  }

  /// 开关状态栏心率通知;通知权限未授予时提示。
  Future<void> _setStatusBar(BuildContext context, bool value) async {
    final ok = await viewModel.setStatusBarEnabled(value);
    if (!ok && context.mounted) {
      _showSnackBar(context, '未授予通知权限,无法在状态栏展示');
    }
  }

  /// 开关 Android 16 实况通知;按失败原因给出提示或设置入口。
  Future<void> _setAndroidLiveUpdate(BuildContext context, bool value) async {
    final result = await viewModel.setAndroidLiveUpdateEnabled(value);
    if (!context.mounted) return;
    switch (result) {
      case LiveUpdateEnableResult.enabled:
        return;
      case LiveUpdateEnableResult.unsupported:
        _showSnackBar(context, '当前系统不支持实况通知');
      case LiveUpdateEnableResult.notificationPermissionDenied:
        _showSnackBar(context, '未授予通知权限,无法开启实况通知');
      case LiveUpdateEnableResult.promotionPermissionRequired:
        // 各系统对这一项的命名不同(原生叫「实时更新」,HyperOS 叫「焦点通知」),
        // 单看「实况通知」字样用户找不到,所以把路径与可能的名称都列出来。
        await _showPromotionPermissionDialog(context);
    }
  }

  /// 解释「实况通知」对应系统里的哪个开关,并提供直达入口。
  Future<void> _showPromotionPermissionDialog(BuildContext context) async {
    final goToSettings = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('需要先允许系统实况通知'),
        content: const Text(
          '状态栏胶囊属于 Android 的「实况通知(Live Updates)」能力,'
          '需要先在系统设置里允许本应用使用。\n\n'
          '开启路径:\n'
          '设置 → 通知与控制中心 → PulseSight →\n'
          '把「焦点通知」和「实时动态」都打开\n\n'
          '注意:两个开关缺一不可。只开「实时动态」时心率只会显示成普通状态栏通知,'
          '不会出现胶囊。\n\n'
          '该权限在不同系统上叫法不同,可能显示为:\n'
          '· 焦点通知 / 实时动态(HyperOS)\n'
          '· 实时更新 / Live updates(原生 Android)\n'
          '· 重要 / 优先通知\n\n'
          '打开后返回本页,再打开开关即可。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('我知道了'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('去设置'),
          ),
        ],
      ),
    );
    if (goToSettings ?? false) {
      await viewModel.openAndroidLiveUpdateSettings();
    }
  }

  /// 开关 OBS 浏览器源;本地服务启动失败时提示。
  Future<void> _setObs(BuildContext context, bool value) async {
    final ok = await viewModel.setObsOverlayEnabled(value);
    if (!ok && context.mounted) {
      _showSnackBar(context, '本地服务启动失败,端口可能被占用');
    }
  }

  void _showSnackBar(BuildContext context, String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }
}

/// 悬浮窗下属的缩进子配置组:内嵌浅底容器 + 分隔线,表达层级从属关系。
class _SubSettingsGroup extends StatelessWidget {
  const _SubSettingsGroup({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 0, AppSpacing.xs, AppSpacing.sm),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHigh.withValues(alpha: 0.55),
          borderRadius: AppRadius.controlBorder,
          border: Border.all(color: AppTheme.panelBorderColor(scheme)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.xs,
            vertical: 2,
          ),
          child: Column(
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0) const CardDivider(),
                children[i],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// OBS 浏览器源地址行:URL + 复制按钮。
class _ObsUrlRow extends StatelessWidget {
  const _ObsUrlRow({required this.url});

  final String url;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Flexible(
          child: Text(
            url,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: scheme.primary),
          ),
        ),
        const SizedBox(width: AppSpacing.xs),
        // Semantics 边界规避 Flutter Windows 的 AXTree 序列化错误
        // (flutter/flutter#182444)。
        Semantics(
          container: true,
          child: Tooltip(
            message: '复制浏览器源地址',
            child: InkWell(
              borderRadius: BorderRadius.circular(4),
              onTap: () async {
                await Clipboard.setData(ClipboardData(text: url));
                if (context.mounted) {
                  ScaffoldMessenger.of(context)
                    ..hideCurrentSnackBar()
                    ..showSnackBar(SnackBar(content: Text('已复制浏览器源地址:$url')));
                }
              },
              child: Padding(
                padding: EdgeInsets.all(AppSpacing.xs),
                child: Icon(Icons.copy, size: 16, color: scheme.primary),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
