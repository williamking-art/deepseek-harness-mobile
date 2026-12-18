/// 连接操作 sheet —— 议题 3「重新配对」与电脑直切的落点。
///
/// ## 两个形态，同一份内容
///
/// [anchor] 为 `null` ⇒ 底部 sheet（空态出路、抽屉连接行 —— 触发点就在下半屏）；
/// 给了锚点 ⇒ 锚定浮层（顶栏状态点）。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../data/app_model.dart';

import '../model/chat_item.dart';
import '../platform/pairing_store.dart';
import '../theme/dsh_colors.dart';
import '../theme/dsh_icons.dart';
import 'connection_summary_block.dart';
import 'dsh_popover.dart';
import 'host_picker_sheet.dart'
    show askHostName, confirmClearHostCache, lastConnectedLabelOf;

/// 连接 sheet 里"换电脑"那几行需要的缝（装配层注入，页面只转发）。
typedef HostSwitchSeam = ({
  /// 除了当前这台还有几台（0 = 不给「切换电脑」这一行）。
  int otherHostCount,
  VoidCallback? onSwitch,
  VoidCallback? onSwitchBack,
  String? switchBackLabel,
  List<PairedHost>? hosts,
  String? currentHostId,
  void Function(String hostId)? onSelectHost,
  Future<void> Function(String hostId, String name)? onRenameHost,
  Future<void> Function(String hostId)? onClearHostCache,
});

/// 弹出连接操作面板。取消（点遮罩 / 「取消」行）不触发任何动作。
Future<void> showConnectionActionsSheet(
  BuildContext context, {
  required AppModel app,
  required VoidCallback onRePair,
  VoidCallback? onOpenSide,
  VoidCallback? onDisconnect,

  /// 重新拨一次（不改偏好）。
  VoidCallback? onReconnect,

  /// 换一条并直接连（弹选择框的动作由调用方实现 —— 它持有 `AppModel`）。
  VoidCallback? onPickEndpoint,

  /// 填一个新地址**只加进表**（换了网络、旧地址全拨不通时的那条出路）。
  VoidCallback? onManualEndpoint,

  /// **切换电脑**的入口与"切回上一台"（`HostSwitchSeam`）。
  HostSwitchSeam? hostSwitch,

  /// **添加一台电脑**（一台手机配多台电脑的入口）。
  VoidCallback? onAddHost,

  /// 触发点矩形。`null` = 底部 sheet。
  Rect? anchor,
}) {
  final c = context.dshColors;
  // 弹层的路由独立于聊天页。原地更新连接状态，保留已改名的电脑列表。
  // 见 .agents/notes/implemented/2026-12-18-chat-session-switch.md
  Widget bodyBuilder(BuildContext _) => ListenableBuilder(
    listenable: app,
    builder: (_, _) {
      final retry =
          !app.userDisconnected &&
          (app.connection == ConnectionStateView.gaveUp ||
              app.connection == ConnectionStateView.busy);
      return _ConnectionActionsBody(
        connection: app.currentConnectionSummary,
        onRePair: onRePair,
        onOpenSide: onOpenSide,
        onDisconnect: onDisconnect,
        onReconnect: retry ? null : onReconnect,
        onRetry: retry
            ? () {
                if (app.connection == ConnectionStateView.busy) {
                  unawaited(app.client.reconnect());
                } else if (app.connection == ConnectionStateView.gaveUp) {
                  unawaited(app.client.start());
                }
              }
            : null,
        onPickEndpoint: onPickEndpoint,
        onManualEndpoint: onManualEndpoint,
        hostSwitch: hostSwitch,
        onAddHost: onAddHost,
      );
    },
  );

  if (anchor != null) {
    return showDshPopover<void>(
      context: context,
      anchor: anchor,
      maxHeightFactor: 0.8,
      body: Builder(builder: bodyBuilder),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: c.layer1,
    builder: (inner) =>
        SafeArea(child: SingleChildScrollView(child: bodyBuilder(inner))),
  );
}

class _ConnectionActionsBody extends StatefulWidget {
  const _ConnectionActionsBody({
    required this.connection,
    required this.onRePair,
    this.onOpenSide,
    this.onDisconnect,
    this.onRetry,
    this.onReconnect,
    this.onPickEndpoint,
    this.onManualEndpoint,
    this.hostSwitch,
    this.onAddHost,
  });

  final ConnectionSummary connection;
  final VoidCallback onRePair;
  final VoidCallback? onOpenSide;
  final VoidCallback? onDisconnect;
  final VoidCallback? onRetry;
  final VoidCallback? onReconnect;
  final VoidCallback? onPickEndpoint;
  final VoidCallback? onManualEndpoint;
  final HostSwitchSeam? hostSwitch;
  final VoidCallback? onAddHost;

  @override
  State<_ConnectionActionsBody> createState() => _ConnectionActionsBodyState();
}

class _ConnectionActionsBodyState extends State<_ConnectionActionsBody> {
  List<PairedHost>? _hosts;

  @override
  void initState() {
    super.initState();
    final raw = widget.hostSwitch?.hosts;
    _hosts = raw == null ? null : List<PairedHost>.of(raw);
  }

  Future<void> _handleRename(
    PairedHost host,
    Future<void> Function(String hostId, String name) onRename,
  ) async {
    final newName = await askHostName(context, host.renameInitial);
    if (newName == null || !mounted) return;
    await onRename(host.hostId, newName);
    if (!mounted) return;
    final current = _hosts;
    if (current == null) return;
    setState(() {
      _hosts = [
        for (final h in current)
          h.hostId == host.hostId ? h.copyWith(customName: newName) : h,
      ];
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.dshColors;
    final hostSwitch = widget.hostSwitch;
    final switchBackLabel = hostSwitch?.switchBackLabel;
    final hosts = _hosts;
    final onAddHost = widget.onAddHost;
    final onManualEndpoint = widget.onManualEndpoint;
    final onReconnect = widget.onReconnect;
    final onRetry = widget.onRetry;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConnectionSummaryBlock(connection: widget.connection),

        // **直切已配对电脑列表（1步直达，消灭多级嵌套弹窗）**
        if (hosts != null && hosts.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '已配对电脑',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: c.labelSecondary,
                  ),
                ),
                if (onAddHost != null)
                  GestureDetector(
                    onTap: () {
                      Navigator.of(context).pop();
                      onAddHost();
                    },
                    child: Row(
                      children: [
                        DshIcon('plus', size: 14, color: c.roleContext),
                        const SizedBox(width: 2),
                        Text(
                          '添加新电脑',
                          style: TextStyle(fontSize: 12, color: c.roleContext),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          for (final host in hosts)
            _HostInlineTile(
              host: host,
              isCurrent: host.hostId == hostSwitch?.currentHostId,
              onTap: () {
                Navigator.of(context).pop();
                hostSwitch?.onSelectHost?.call(host.hostId);
              },
              onRename: hostSwitch?.onRenameHost == null
                  ? null
                  : () => _handleRename(host, hostSwitch!.onRenameHost!),
              onClearCache: hostSwitch?.onClearHostCache == null
                  ? null
                  : () => confirmClearHostCache(
                      context,
                      host,
                      hostSwitch!.onClearHostCache!,
                    ),
            ),
        ] else if (hostSwitch != null &&
            hostSwitch.otherHostCount > 0 &&
            hostSwitch.onSwitch != null)
          ListTile(
            leading: const DshIcon(
              'workspaceTree',
              size: 18,
              color: DshColors.labelSecondary,
            ),
            title: const Text('切换电脑'),
            subtitle: Text(
              hostSwitch.otherHostCount == 1
                  ? '还有 1 台已配对的电脑'
                  : '还有 ${hostSwitch.otherHostCount} 台已配对的电脑',
            ),
            onTap: () {
              Navigator.of(context).pop();
              hostSwitch.onSwitch?.call();
            },
          ),

        if (hostSwitch?.onSwitchBack != null)
          ListTile(
            leading: const DshIcon(
              'chevronLeft',
              size: 18,
              color: DshColors.labelSecondary,
            ),
            title: const Text('切回上一台'),
            subtitle: Text(
              switchBackLabel == null || switchBackLabel.isEmpty
                  ? '回到刚才那台电脑'
                  : '回到「$switchBackLabel」',
            ),
            onTap: () {
              Navigator.of(context).pop();
              hostSwitch?.onSwitchBack?.call();
            },
          ),

        // 仅在未内联展示电脑列表时显示独立的「添加电脑」行
        if (onAddHost != null && (hosts == null || hosts.isEmpty))
          ListTile(
            leading: const DshIcon(
              'plus',
              size: 18,
              color: DshColors.labelSecondary,
            ),
            title: const Text('添加电脑'),
            subtitle: const Text('扫另一台的配对码；当前这台不会被清掉'),
            onTap: () {
              Navigator.of(context).pop();
              onAddHost();
            },
          ),

        // **手动填写电脑地址（换网或自建中转直接配 IP 出路）**
        if (onManualEndpoint != null)
          ListTile(
            leading: const DshIcon(
              'link',
              size: 18,
              color: DshColors.labelSecondary,
            ),
            title: const Text('手动填写电脑地址'),
            subtitle: const Text('填完只加进表，不会自动连'),
            onTap: () {
              Navigator.of(context).pop();
              onManualEndpoint();
            },
          ),

        if (onReconnect != null)
          ListTile(
            leading: const DshIcon(
              'refresh',
              size: 18,
              color: DshColors.labelSecondary,
            ),
            title: const Text('重新连接'),
            onTap: () {
              Navigator.of(context).pop();
              onReconnect();
            },
          ),

        if (onRetry != null)
          ListTile(
            leading: const DshIcon(
              'refresh',
              size: 18,
              color: DshColors.labelSecondary,
            ),
            title: const Text('重试连接'),
            onTap: () {
              Navigator.of(context).pop();
              onRetry();
            },
          ),

        ListTile(
          title: const Center(child: Text('取消')),
          onTap: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}

class _HostInlineTile extends StatelessWidget {
  const _HostInlineTile({
    required this.host,
    required this.isCurrent,
    required this.onTap,
    this.onRename,
    this.onClearCache,
  });

  final PairedHost host;
  final bool isCurrent;
  final VoidCallback onTap;
  final VoidCallback? onRename;
  final VoidCallback? onClearCache;

  @override
  Widget build(BuildContext context) {
    final c = context.dshColors;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: isCurrent ? c.roleContext : c.labelTertiary,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          host.label,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: isCurrent
                                ? FontWeight.w600
                                : FontWeight.normal,
                            color: isCurrent
                                ? c.labelPrimary
                                : c.labelSecondary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (isCurrent) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: c.layer2,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            '当前',
                            style: TextStyle(
                              fontSize: 10,
                              color: c.roleContext,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${host.shortCode} · ${lastConnectedLabelOf(host.lastConnectedAt)}',
                    style: TextStyle(fontSize: 11, color: c.labelCaption),
                  ),
                ],
              ),
            ),
            if (onRename != null)
              IconButton(
                icon: DshIcon('edit', size: 15, color: c.labelTertiary),
                tooltip: '改名',
                onPressed: onRename,
              ),
            if (onClearCache != null)
              IconButton(
                icon: DshIcon('trash', size: 15, color: c.labelTertiary),
                tooltip: '清空此电脑缓存',
                onPressed: onClearCache,
              ),
          ],
        ),
      ),
    );
  }
}
