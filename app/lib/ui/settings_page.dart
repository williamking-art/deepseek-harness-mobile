/// 设置页 —— 第一版四组：**通用 / 模型 / 连接方式 / 关于与连接**。
///
/// ## 为什么是这四组
///
/// `docs/settings-porting-notes.md` 的第一版分组有 5 组（账号 / 通用 / 模型 /
/// 内置插件 / Agent 预设 / 关于连接），其余组还没搬。**不摆占位行** ——
/// 一行点下去只弹"还没做"的假入口，比没有这一行更糟（用户会以为功能坏了）。
/// 本版落地的判据是**这一行点了真的有作用**：
///
/// - **通用**：四项手机本地偏好（DSH 的"纯 UI 偏好"，§7.1 已论证**有意
///   偏离**存手机本地）。其中"工作步骤展示 / 性能与用量"直接影响对话流与
///   统计条的呈现，"繁忙时发送"就是输入区那个二选一（同一状态两个入口，
///   与 DSH 桌面把它放设置页一致）。
/// - **模型**：只读。当前模型与 provider 目录来自电脑侧真值
///   （`session/modelCatalog` + `modelSelection` 投影），拉取失败的 provider
///   **列出来**（静默丢掉 = "key 没配"在手机上毫无痕迹）。
/// - **连接方式**：端点选择器（`AppModel.endpoints`，序即偏好）。
/// - **关于与连接**：App 版本 + 连接状态。
///
/// 快捷键（无物理键盘）、内置插件 / Agent 预设 / 账号（都要先扩连接器方法面）
/// **不进本版** —— 依据见 `docs/settings-porting-notes.md` §10。
///
/// Note: 为什么只落四组、以及三项通用偏好为何存手机本地（有意偏离 DSH）——
/// 见 .agents/notes/implemented/2026-10-17-settings-page-v1-four-groups.md
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_update.dart';
import '../core/endpoint.dart';
import '../core/error_log.dart';
import '../data/app_model.dart';
import '../model/agent_preset.dart';
import '../model/appearance.dart';
import '../model/chat_item.dart';
import '../model/model_catalog.dart';
import '../model/permission.dart';
import '../model/preferences.dart';
import '../model/send_mode.dart';
import '../model/theme_mode.dart';
import '../platform/updater.dart';
import '../theme/dsh_colors.dart';
import '../theme/dsh_icons.dart';
import '../wire/reading.dart';
import 'add_endpoint_dialog.dart';
import 'connection_summary_block.dart';
import 'dsh_app_bar.dart';
import 'dsh_sheet.dart';
import 'dsh_toast.dart';

/// 设置页（从抽屉底栏「设置」 push 进来）。
class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    required this.app,
    required this.theme,
    required this.onThemeMode,
    required this.onTransparency,
    required this.hasWallpaper,
    required this.onPickWallpaper,
    required this.onClearWallpaper,
    this.errorLog,
    this.autoUploadEnabled = false,
    this.lastUploadedAtMs,
    this.lastUploadError,
    this.onUploadErrorLog,
    this.onClearErrorLog,
  });

  final AppModel app;

  /// 外观真值（主题三档 + 透明度），**读它就是读活值**。
  ///
  /// 2026-10-31 起由"传当下的值"改成"传控制器"：这一页是 Navigator 栈里的一条
  /// 路由，父层重建不会重建它，于是"改完主题、行右端还是旧值"直到重开设置页。
  final ThemeController theme;

  /// 换主题。真值在 `ThemeController`（落盘 + 通知），这一层只转发。
  ///
  /// 返回 `Future`：切主题要**落盘**（`meta` 表），而 `_pickEnum` 的
  /// `onPicked` 统一收 `Future<void> Function(T)`（其它偏好也都是异步落盘的）。
  /// 用 `ValueSetter` 会让类型不匹配，也会让"落盘失败了"无处可等。
  final Future<void> Function(DshThemeMode) onThemeMode;

  /// 换透明度（`0`..`100` 整数百分数），落盘由装配层负责。
  final Future<void> Function(int) onTransparency;

  /// 有没有壁纸（真值是那张文件在不在，见 `platform/wallpaper_store.dart`）。
  final bool hasWallpaper;

  /// 从相册挑一张（失败由装配层统一弹提示）。
  final Future<void> Function() onPickWallpaper;

  /// 去掉壁纸。
  final Future<void> Function() onClearWallpaper;

  /// 本地收集的诊断/报错日志。
  final ErrorLog? errorLog;

  /// 是否已开启自动上传至自建接收端。
  final bool autoUploadEnabled;

  /// 最近一次自动/手动上报时间戳（ms）。
  final int? Function()? lastUploadedAtMs;

  /// 最近一次上报失败原因。
  final String? Function()? lastUploadError;

  /// 手动立即上传待上报日志。
  final Future<bool> Function()? onUploadErrorLog;

  /// 清空本地诊断日志。
  final Future<void> Function()? onClearErrorLog;

  @override
  Widget build(BuildContext context) {
    final c = context.dshColors;
    // **外观两件提成局部变量**：下面的 `builder: (context, _) => ListView(...)`
    // 是箭头函数体，而箭头体里 `widget.x` 不总被解析（实测报
    // `Undefined name 'widget'`）。提成本地变量既绕开这点，读起来也短。
    final onThemeMode = this.onThemeMode;
    return Scaffold(
      backgroundColor: c.bgBase,
      appBar: AppBar(
        backgroundColor: c.sidebar,
        foregroundColor: c.labelPrimary,
        // 图标照原型设置页的返回键（`chevronLeft`）—— 与顶栏同一套按钮，
        // 不引 Material 的默认返回箭头（那会多一套视觉）。
        leading: DshAppBarButton(
          icon: 'chevronLeft',
          tooltip: '返回',
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        title: Text(
          '设置',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w500,
            color: c.labelPrimary,
          ),
        ),
      ),
      // **整页听 `AppModel`**：端点表、拨号记录、连接状态、偏好都会变，
      // 不监听就等于列表永远停在首帧（与 `main.dart` 听抽屉同一条理由）。
      // 同时听外观控制器：主题/透明度改完，这两行要立刻显示新值。
      body: ListenableBuilder(
        listenable: Listenable.merge([app, theme]),
        builder: (context, _) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          children: [
            // 与连接 sheet 顶部同一块。**在设置页它是入口**：
            // 点一下换一条并直接连（会断当前连接），右边图标只重连。
            // 下面的队列只管排序与管理，点行不再触发重拨。
            ConnectionSummaryBlock(
              connection: app.currentConnectionSummary,
              onTap: () => pickEndpointToConnect(context, app),
              onReconnect: () => reconnectNow(context, app),
              reconnecting: app.connection == ConnectionStateView.connecting,
            ),
            const _SectionTitle('通用'),
            // **DSH 的 general 组里 order 最靠前的一行（-20）**：
            // 新会话的默认权限档。值存在**电脑侧**（`permission.defaultPreset`），
            // 目录来自 `permission.catalog` 的 `defaultOptions` —— 拿不到目录就**点不动**
            // （`onTap: null`），而不是摆一份手抄的三档。
            _SettingPickerRow(
              icon: 'shield',
              label: '新会话默认权限',
              value: _permissionDefaultLabel(app),
              onTap: app.permissionCatalog == null
                  ? null
                  : () => unawaited(_pickPermissionDefault(context, app)),
            ),
            // **主题（浅 / 深 / 跟随系统）** —— 2026-10-19 加。
            //
            // DSH 的 `design-platform.css` 一上来就有两套（浅色是 `:root`、
            // 深色是覆盖块），我们原先只落了深色；现在补齐，入口放在
            // "只影响这台手机的呈现"那一组里 —— 主题正是这么一类设置。
            _PrefRow(
              icon: 'dark',
              label: '主题',
              value: theme.mode.label,
              onTap: () => _pickEnum<DshThemeMode>(
                context: context,
                title: '主题',
                values: DshThemeMode.values,
                labelOf: (v) => v.label,
                current: theme.mode,
                onPicked: onThemeMode,
              ),
            ),
            // **背景 / 透明度** —— 2026-10-31 加，手机侧自有的外观（DSH 没有
            // 这两项）。为什么算"有意偏离"，见
            // `.agents/notes/implemented/2026-10-31-wallpaper-and-surface-alpha.md`。
            _PrefRow(
              icon: 'compareSplit',
              label: '背景',
              value: hasWallpaper ? '已设置' : '无',
              onTap: () => unawaited(_pickBackground(context)),
            ),
            _PrefRow(
              icon: 'slidersTwo',
              label: '透明度',
              value: transparencyLabel(theme.transparency),
              onTap: () => unawaited(_pickTransparency(context)),
            ),
            // **界面字号**（App 内档位，叠在系统字号之上）。
            //
            // 与 DSH 的「字号大小」（10–22、只影响会话内容）**有意偏离**：手机屏更小，
            // 用户要的是"整个界面一起大"，而"只放大内容"会把内容/chrome 的对比从
            // 1.27 拉到 2.0（用户原话「丑」）。这一版改成倍率四档、全局等比放大 ——
            // 等比不改变任何比例，所以不会丑。取舍见
            // `.agents/notes/implemented/2026-10-22-global-ui-scale.md`。
            _PrefRow(
              icon: 'personalization',
              label: '界面字号',
              value: kUiScaleLabels[app.uiScaleIndex],
              onTap: () => _pickUiScale(context, app),
            ),
            _PrefRow(
              icon: 'checklist',
              label: '工作步骤展示',
              value: app.transcriptView.label,
              onTap: () => _pickEnum<TranscriptView>(
                context: context,
                title: '工作步骤展示',
                values: TranscriptView.values,
                labelOf: (v) => v.label,
                current: app.transcriptView,
                onPicked: app.setTranscriptView,
              ),
            ),
            // **工作步骤收起时机**：只在有轮组之后才有语义（一轮收口后，
            // 那一轮的过程什么时候收起来）。DSH 把它与「工作步骤展示」放在
            // 同一行组件里的第二项（`ui-chat/src/chat-settings.ts:15,21`）；
            // 手机上一行一项，读起来更直白。
            _PrefRow(
              icon: 'compact',
              label: '工作步骤收起时机',
              value: app.collapseTiming.label,
              onTap: () => _pickEnum<CollapseTiming>(
                context: context,
                title: '工作步骤收起时机',
                values: CollapseTiming.values,
                labelOf: (v) => v.label,
                current: app.collapseTiming,
                onPicked: app.setCollapseTiming,
              ),
            ),
            _PrefRow(
              icon: 'gauge',
              label: '性能与用量',
              value: app.performanceUsage.label,
              onTap: () => _pickEnum<PerformanceUsage>(
                context: context,
                title: '性能与用量',
                values: PerformanceUsage.values,
                labelOf: (v) => v.label,
                current: app.performanceUsage,
                onPicked: app.setPerformanceUsage,
              ),
            ),
            _PrefRow(
              icon: 'queue',
              label: '繁忙时发送',
              value: app.sendMode.label,
              onTap: () => _pickEnum<SendMode>(
                context: context,
                title: '繁忙时的发送行为',
                values: SendMode.values,
                labelOf: (v) => v.label,
                current: app.sendMode,
                onPicked: app.setSendMode,
              ),
            ),
            // **以上是手机本地偏好，以下是电脑侧真值**（`settings.describe` /
            // `settings.update`）：前者只影响这台手机（有意偏离，见文件头），后者改的是
            // 电脑。界面不为这个区别写一段小字 —— 分组标题与图标已经说了。
            _SettingPickerRow(
              icon: 'agentPreset',
              label: '新任务默认模式',
              value: _agentPresetDefaultLabel(app),
              onTap: app.agentPresetRoster == null
                  ? null
                  : () => unawaited(_pickAgentPresetDefault(context, app)),
            ),
            _SettingSwitchRow(
              icon: 'share',
              label: '上传 Session Log',
              note: '帮助改进 DeepSeek 模型与产品；只在使用官方模型 API 时生效',
              // **没读到就是 `null`，不是 `false`**：画成"关"会让用户以为
              // 这项被显式关掉了（读面缺失时它一次都没读到过）。
              value: app.settingsOf('session-log-deepseek') == null
                  ? null
                  : app.settingsValue('session-log-deepseek', 'enabled') ==
                        true,
              onChanged: app.settingsOf('session-log-deepseek') == null
                  ? null
                  : (value) => unawaited(_setSessionLog(context, app, value)),
            ),
            // **通知不在这里造开关**：声音/震动/重要级归系统渠道（平台规矩 ——
            // 渠道一经创建，App 改不了它们）。这一行只说"系统给了没"，
            // 点它去把权限要回来、或去调系统渠道设置。
            _PrefRow(
              icon: 'alarmClock',
              label: '通知与后台保活',
              value: app.notifyGranted == null
                  ? '未读到'
                  : (app.notifyGranted! ? '已开启' : '点这里开启'),
              onTap: () => unawaited(_onNotifyTap(context, app)),
            ),
            // **用量不在设置页**：2026-10-19 用户原话「用量在侧滑窗口菜单
            // 单独页面啊，这不是显眼，因为这个挺常用的，你藏太深了」。
            // 所以它是**抽屉底栏的一枚**（`main.dart` 的 `DrawerFootItem`），
            // 点开是独立一页（`ui/usage_page.dart`）。设置页只留不常改的偏好。
            const _SectionTitle('模型'),
            _ModelSection(app: app),
            const _SectionTitle('连接方式'),
            const _EndpointNote(),
            if (app.endpoints.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 4,
                  vertical: 12,
                ),
                child: Text(
                  '还没有端点：配对成功后会自动列在这里。',
                  style: TextStyle(fontSize: 13, color: c.labelSecondary),
                ),
              )
            else
              _EndpointCard(app: app),
            if (app.hiddenEndpointIds.isNotEmpty) _HiddenEndpoints(app: app),
            const SizedBox(height: 8),
            _AddEndpointButton(app: app),
            const _SectionTitle('关于与连接'),
            _PrefRow(
              icon: 'info',
              label: 'App 版本',
              value: kAppVersion,
              onTap: () => _copy(context, kAppVersion),
            ),
            // 查更新：**用户点才查**（启动时也静默查一次，结论落在这行）。
            // 查不到如实说"查不到最新版本"，绝不显示"已是最新"。
            _PrefRow(
              icon: 'refresh',
              label: '检查更新',
              value: app.updateChecking
                  ? '查询中…'
                  : (app.appUpdate?.label ?? '点这里检查'),
              onTap: () => unawaited(_checkUpdate(context, app)),
            ),
            // **两个版本并排**（排错必需）：手机是哪一版、电脑上的 DSH 是哪一版。
            // 电脑侧版本来自 `repo.info.dshVersion`（宿主运行时真值）；拿不到说"未读到"，
            // 绝不拿连接器自己的 package.json 版本冒充。
            _PrefRow(
              icon: 'code',
              label: '电脑侧 DSH 版本',
              value: app.dshVersion ?? '未读到',
              onTap: () {
                final version = app.dshVersion;
                if (version != null) unawaited(_copy(context, version));
              },
            ),
            _PrefRow(
              icon: 'globe',
              label: '连接状态',
              value: connectionLabel(app.connection),
              onTap: null,
            ),
            if (errorLog != null)
              _ErrorLogPrefRow(
                log: errorLog!,
                onTap: () => unawaited(_openErrorLog(context)),
              ),
          ],
        ),
      ),
    );
  }

  /// 背景：从相册选 / 去掉。
  Future<void> _pickBackground(BuildContext context) async {
    final action = await showDshSheet<String>(
      context: context,
      title: '背景',
      body: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DshPickerRow(
            name: '从相册选一张',
            // **另存一份**的理由要写在用户看得见的地方：引用相册路径的话，
            // 权限被收回或原图被删，壁纸某天会忽然变白。
            tags: ['会另存一份到 App 私有目录，不引用相册原图'],
            selected: false,
            icon: 'plus',
            onTap: () => Navigator.of(context).pop('pick'),
          ),
          if (hasWallpaper)
            DshPickerRow(
              name: '去掉背景',
              tags: ['回到纯色底'],
              selected: false,
              icon: 'trash',
              onTap: () => Navigator.of(context).pop('clear'),
            ),
        ],
      ),
    );
    if (action == null || !context.mounted) return;
    if (action == 'pick') {
      await onPickWallpaper();
      return;
    }
    if (action == 'clear') await onClearWallpaper();
  }

  /// 透明度：一张 sheet 里拖滑杆，**拖的时候就生效**（背后整页跟着变）。
  Future<void> _pickTransparency(BuildContext context) => showDshSheet<void>(
    context: context,
    title: '透明度',
    body: _TransparencySlider(
      initial: theme.transparency,
      onChanged: onTransparency,
    ),
  );

  /// 复制到剪贴板（版本号一行）。
  Future<void> _copy(BuildContext context, String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!context.mounted) return;
    DshToast.show(context, '已复制');
  }

  Future<void> _openErrorLog(BuildContext context) async {
    final log = errorLog;
    if (log == null) return;
    await showDshSheet<void>(
      context: context,
      title: '诊断与报错日志',
      body: _ErrorLogSheet(
        log: log,
        app: app,
        autoUploadEnabled: autoUploadEnabled,
        lastUploadedAtMs: lastUploadedAtMs,
        lastUploadError: lastUploadError,
        onUpload: onUploadErrorLog,
        onClear: onClearErrorLog,
      ),
    );
  }

  /// 查一次更新并给回执。有新版弹窗下载安装，无新版 Toast 回执。
  Future<void> _checkUpdate(BuildContext context, AppModel app) async {
    await app.checkAppUpdate();
    if (!context.mounted) return;
    final update = app.appUpdate;
    if (update == null) return;
    if (update.hasUpdate) {
      await showUpdateDialog(
        context,
        version: update.latest ?? '',
        url: update.url,
        changelog: update.changelog,
      );
    } else {
      DshToast.show(
        context,
        update.label,
        kind: update.error == null ? DshToastKind.info : DshToastKind.error,
      );
    }
  }
}

/// 选界面字号档位（四档，底部 sheet）。
///
/// 选完**整棵树的文字一起变**（`main.dart` 的 `_uiScaled` 把它乘进
/// `MediaQuery.textScaler`），所以这个 sheet 自己也会跟着变 —— 那是想要的反馈。
Future<void> _pickUiScale(BuildContext context, AppModel app) async {
  final picked = await showDshSheet<int>(
    context: context,
    title: '界面字号',
    body: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < kUiScaleSteps.length; i += 1)
          DshPickerRow(
            name: kUiScaleLabels[i],
            tags: ['${(kUiScaleSteps[i] * 100).round()}%'],
            selected: i == app.uiScaleIndex,
            onTap: () => Navigator.of(context).pop(i),
          ),
      ],
    ),
  );
  if (picked == null) return;
  await app.setUiScaleIndex(picked);
}

/// 选一个枚举值（底部 sheet，行结构照 §7.9）。
Future<void> _pickEnum<T>({
  required BuildContext context,
  required String title,
  required List<T> values,
  required String Function(T) labelOf,
  required T current,
  required Future<void> Function(T) onPicked,
}) async {
  final picked = await showDshSheet<T>(
    context: context,
    title: title,
    body: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final value in values)
          DshPickerRow(
            name: labelOf(value),
            selected: value == current,
            onTap: () => Navigator.of(context).pop(value),
          ),
      ],
    ),
  );
  if (picked != null) await onPicked(picked);
}

/// 权限档的显示名：**目录里查得到就用目录的名字**，查不到照原值显示（不猜、不翻译）。
String _permissionDefaultLabel(AppModel app) {
  final catalog = app.permissionCatalog;
  final value =
      app.settingsValue('permission', 'defaultPreset') as String? ??
      catalog?.defaultPreset;
  if (value == null || value.isEmpty) return '未读到';
  for (final preset in catalog?.defaultOptions ?? const <PermissionPreset>[]) {
    if (preset.value == value) {
      return preset.name.isEmpty ? preset.value : preset.name;
    }
  }
  for (final preset in catalog?.options ?? const <PermissionPreset>[]) {
    if (preset.value == value) {
      return preset.name.isEmpty ? preset.value : preset.name;
    }
  }
  return value;
}

/// 选「新会话默认权限」（写 `permission.defaultPreset`）。
Future<void> _pickPermissionDefault(BuildContext context, AppModel app) async {
  final catalog = app.permissionCatalog;
  if (catalog == null) return;
  // `defaultOptions` 才是"能当默认"的那几档（`Auto review` 只在当前会话门里出现）。
  final options = catalog.defaultOptions;
  if (options.isEmpty) return;
  final current =
      app.settingsValue('permission', 'defaultPreset') as String? ??
      catalog.defaultPreset;
  final picked = await showDshSheet<String>(
    context: context,
    title: '新会话默认权限',
    body: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final preset in options)
          DshPickerRow(
            name: preset.name.isEmpty ? preset.value : preset.name,
            tags: [
              if (preset.description != null) preset.description!,
              preset.value,
            ],
            selected: preset.value == current,
            onTap: () => Navigator.of(context).pop(preset.value),
          ),
      ],
    ),
  );
  if (picked == null || picked == current) return;
  final ok = await app.updateSetting('permission', 'defaultPreset', picked);
  if (!ok && context.mounted) _showSettingFailure(context, app);
}

/// 新任务默认模式的显示名（`agent-preset-registry.selectedDefault`）。
String _agentPresetDefaultLabel(AppModel app) {
  final value = app.settingsValue('agent-preset-registry', 'selectedDefault');
  if (value is! String || value.isEmpty) return '未读到';
  for (final option
      in app.agentPresetRoster?.options ?? const <AgentPresetOption>[]) {
    if (option.id == value) return option.displayName;
  }
  return value;
}

/// 选「新任务默认模式」（写 `agent-preset-registry.selectedDefault`）。
Future<void> _pickAgentPresetDefault(BuildContext context, AppModel app) async {
  final roster = app.agentPresetRoster;
  if (roster == null || !roster.available) return;
  final current = app.settingsValue('agent-preset-registry', 'selectedDefault');
  final picked = await showDshSheet<String>(
    context: context,
    title: '新任务默认模式',
    body: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final option in roster.options)
          DshPickerRow(
            name: option.displayName,
            tags: [
              if (option.description != null) option.description!,
              option.id,
            ],
            selected: option.id == current,
            onTap: () => Navigator.of(context).pop(option.id),
          ),
      ],
    ),
  );
  if (picked == null || picked == current) return;
  final ok = await app.updateSetting(
    'agent-preset-registry',
    'selectedDefault',
    picked,
  );
  if (!ok && context.mounted) _showSettingFailure(context, app);
}

/// 上传 Session Log 的开关（写 `session-log-deepseek.enabled`）。
Future<void> _setSessionLog(
  BuildContext context,
  AppModel app,
  bool value,
) async {
  final ok = await app.updateSetting('session-log-deepseek', 'enabled', value);
  if (!ok && context.mounted) _showSettingFailure(context, app);
}

/// 「通知与后台保活」那一行：没权限就去要，有了就带用户去系统渠道设置。
///
/// **不在这里造"震动/声音"开关**：那些归系统渠道（平台明文：渠道一经创建，
/// 声音/震动/重要级由用户完全控制）。我们能做的只有"要权限"和"把用户送到
/// 那个页面"，两件都不是第二份真值。
Future<void> _onNotifyTap(BuildContext context, AppModel app) async {
  final granted = app.notifyGranted;
  if (granted == true) {
    await app.openNotificationSettings();
    return;
  }
  final ok = await app.requestNotifyPermission();
  if (ok || !context.mounted) return;
  // 被拒（或系统不再弹窗）：**明说后果**，不假装开着。
  DshToast.show(
    context,
    '没有通知权限：退到后台不会提醒（点这里可在系统设置里打开）',
    kind: DshToastKind.error,
  );
}

/// 改电脑侧设置失败时的一句话（**说清是哪条错误**，不吞掉）。
void _showSettingFailure(BuildContext context, AppModel app) {
  final error = app.lastError;
  DshToast.show(
    context,
    error == null ? '改设置失败' : '改设置失败：${error.code.wire}',
    kind: DshToastKind.error,
  );
}

/// 一行「电脑侧设置」：值来自 `settings.describe`，点开是选择器。
///
/// 与 [_PrefRow] 的区别是**它写电脑侧**（`settings.update`），而且拿不到值时
/// `onTap` 为 `null` —— 行还在（用户知道有这个设置），但点不动（不摆假入口）。
class _SettingPickerRow extends StatelessWidget {
  const _SettingPickerRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.onTap,
  });

  final String icon;
  final String label;
  final String value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.dshColors;
    return ListTile(
      dense: true,
      enabled: onTap != null,
      leading: DshIcon(icon, size: 18, color: c.labelSecondary),
      title: Text(label, style: TextStyle(fontSize: 14, color: c.labelPrimary)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(value, style: TextStyle(fontSize: 13, color: c.labelCaption)),
          const SizedBox(width: 4),
          DshIcon('chevronRight', size: 14, color: c.labelTertiary),
        ],
      ),
      onTap: onTap,
    );
  }
}

/// 一行「电脑侧开关」（Session Log）。
class _SettingSwitchRow extends StatelessWidget {
  const _SettingSwitchRow({
    required this.icon,
    required this.label,
    required this.note,
    required this.value,
    required this.onChanged,
  });

  final String icon;
  final String label;
  final String note;

  /// `null` = **没读到**（电脑侧没回这个 ns / 连不上）。
  ///
  /// 不许把"不知道"画成"关"：`null == true` 是 `false`，界面于是给出一个
  /// 从未读到过的具体状态（memory.md 第八条教训"生产路径上的假数据"）。
  /// 未读到时**不画开关**，trailing 写"未读到" —— 与旁边三项同一个口径。
  final bool? value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.dshColors;
    final known = value;
    if (known == null) {
      return ListTile(
        dense: true,
        leading: DshIcon(icon, size: 18, color: c.labelSecondary),
        title: Text(
          label,
          style: TextStyle(fontSize: 14, color: c.labelPrimary),
        ),
        subtitle: Text(
          note,
          style: TextStyle(fontSize: 11, color: c.labelTertiary),
        ),
        trailing: Text(
          '未读到',
          style: TextStyle(fontSize: 13, color: c.labelCaption),
        ),
      );
    }
    return SwitchListTile.adaptive(
      dense: true,
      value: known,
      onChanged: onChanged,
      secondary: DshIcon(icon, size: 18, color: c.labelSecondary),
      title: Text(label, style: TextStyle(fontSize: 14, color: c.labelPrimary)),
      subtitle: Text(
        note,
        style: TextStyle(fontSize: 11, color: c.labelTertiary),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.dshColors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 2),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: c.labelSecondary,
        ),
      ),
    );
  }
}

/// 一行偏好（`[图标 + 名称] [当前值]`）。
class _PrefRow extends StatelessWidget {
  const _PrefRow({
    required this.icon,
    required this.label,
    required this.value,
    this.onTap,
  });

  final String icon;
  final String label;
  final String value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.dshColors;
    return ListTile(
      dense: true,
      leading: DshIcon(icon, size: 18, color: c.labelSecondary),
      title: Text(label, style: TextStyle(fontSize: 14, color: c.labelPrimary)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(value, style: TextStyle(fontSize: 13, color: c.labelCaption)),
          if (onTap != null) ...[
            const SizedBox(width: 4),
            DshIcon('chevronRight', size: 14, color: c.labelTertiary),
          ],
        ],
      ),
      onTap: onTap,
    );
  }
}

/// 偏好组下方的一行小字（说清这一组的边界）。
class _PrefNote extends StatelessWidget {
  const _PrefNote(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.dshColors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
      child: Text(
        text,
        style: TextStyle(fontSize: 11, height: 17 / 11, color: c.labelTertiary),
      ),
    );
  }
}

/// 透明度的滑杆（在 sheet 里，**拖动即生效**）。
///
/// 没有下限、没有说明文字：`0%`（表面实心）到 `100%`（只剩壁纸）都可用。
/// 为什么自己存一份 `_value`：滑杆跟手要靠本地状态，而真值在
/// `ThemeController`（经 `onChanged` 写回）。两者同步的代价只是一次 `setState`，
/// 换来拖动时不掉帧、不跳。
class _TransparencySlider extends StatefulWidget {
  const _TransparencySlider({required this.initial, required this.onChanged});

  final int initial;
  final Future<void> Function(int) onChanged;

  @override
  State<_TransparencySlider> createState() => _TransparencySliderState();
}

class _TransparencySliderState extends State<_TransparencySlider> {
  late double _value = widget.initial.toDouble();

  @override
  Widget build(BuildContext context) {
    final c = context.dshColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: Text(
            transparencyLabel(_value.round()),
            style: TextStyle(fontSize: 13, color: c.labelCaption),
          ),
        ),
        Slider(
          value: _value,
          // 区间与档位都来自 `model/appearance.dart`，不在这里写第二份数。
          min: kTransparencyOpaque.toDouble(),
          max: kTransparencyMax.toDouble(),
          // 1% 一格：拖到哪儿就是哪儿，落盘的整数百分数不会与显示打架。
          divisions: kTransparencyMax - kTransparencyOpaque,
          label: transparencyLabel(_value.round()),
          activeColor: c.accentBlue,
          inactiveColor: c.layer3,
          onChanged: (value) {
            setState(() => _value = value);
            unawaited(widget.onChanged(value.round()));
          },
        ),
      ],
    );
  }
}

/// 模型组：只读展示电脑侧真值 + 拉取失败的 provider。
class _ModelSection extends StatelessWidget {
  const _ModelSection({required this.app});

  final AppModel app;

  @override
  Widget build(BuildContext context) {
    final catalog = app.modelCatalog;
    final current = app.currentModel;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PrefRow(
          icon: 'sparkle',
          label: '当前模型',
          value: current == null
              ? '未选择'
              : '${catalog?.displayNameOf(provider: current.provider, model: current.model) ?? current.label} · ${current.provider}',
          onTap: null,
        ),
        if (catalog != null)
          _PrefRow(
            icon: 'listPen',
            label: '可用模型',
            value:
                '${catalog.allEntries.length} 个 · '
                '${catalog.groups.length} 个 provider',
            onTap: null,
          ),
        // **拉取失败的 provider 必须列出来**：静默丢掉 = "key 没配"在手机上
        // 毫无痕迹，而用户看到的是"我的 provider 不见了"。
        for (final failure
            in catalog?.failures ?? const <ModelCatalogFailure>[])
          _PrefRow(
            icon: 'warningTriangle',
            label: '${failure.name} 拉取失败',
            value: failure.message,
            onTap: null,
          ),
        const _PrefNote('提供商与密钥在电脑上改（DSH 的模型设置页）。'),
      ],
    );
  }
}

/// 连接方式组上方的一行小字。
class _EndpointNote extends StatelessWidget {
  const _EndpointNote();

  @override
  Widget build(BuildContext context) {
    final c = context.dshColors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: Text(
        '按这里的顺序自动拨，拨不通顺延；点一行设为首选。',
        style: TextStyle(fontSize: 12, color: c.labelTertiary),
      ),
    );
  }
}

class _EndpointCard extends StatelessWidget {
  const _EndpointCard({required this.app});

  final AppModel app;

  @override
  Widget build(BuildContext context) {
    final c = context.dshColors;
    final endpoints = app.endpoints;
    if (endpoints.isEmpty) return const SizedBox.shrink();
    return Container(
      decoration: BoxDecoration(
        color: c.layer1,
        borderRadius: BorderRadius.circular(12),
      ),
      clipBehavior: Clip.antiAlias,
      // **可拖动排序**：队列的顺序就是自动拨号的优先级，拖比"点一下置顶"精确
      // （用户原话："队列最好可以拖动换位置"）。
      //
      // `shrinkWrap` + `NeverScrollable`：这张卡嵌在外层 `ListView` 里，
      // 它自己不该再滚 —— 否则内层滚动会吃掉外层的拖动与页面滚动。
      child: ReorderableListView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        buildDefaultDragHandles: false,
        itemCount: endpoints.length,
        onReorder: (oldIndex, newIndex) async {
          // `ReorderableListView` 的 `newIndex` 是"插入位置"，向下拖时要减一。
          final target = newIndex > oldIndex ? newIndex - 1 : newIndex;
          await app.moveEndpoint(oldIndex, target);
        },
        itemBuilder: (context, index) => Column(
          key: ValueKey(endpoints[index].id),
          mainAxisSize: MainAxisSize.min,
          children: [
            // 分隔线画在**行前面**而不是行里：拖动时它跟着行一起走，
            // 而"行与行之间的线"是静态的。
            if (index > 0) Divider(height: 1, color: c.border()),
            _EndpointRow(app: app, endpoint: endpoints[index], index: index),
          ],
        ),
      ),
    );
  }
}

class _EndpointRow extends StatelessWidget {
  const _EndpointRow({
    required this.app,
    required this.endpoint,
    required this.index,
  });

  final AppModel app;

  final Endpoint endpoint;

  /// 在队列里的位置（拖动排序用）。
  final int index;

  @override
  Widget build(BuildContext context) {
    final c = context.dshColors;
    // 「当前连接」只在**真的在服务态**时给：拨通记录是跨连接保留的，
    // 重连中把上一条连接的赢家标成"当前"会和顶栏/连接 sheet 的说法打架
    //（那边此时说的是"重连中…"）。同一个事实只有一套说法。
    final isActive =
        app.connection == ConnectionStateView.serving &&
        app.activeEndpoint?.id == endpoint.id;
    final isFirst = app.endpoints.first.id == endpoint.id;
    final (status, statusColor) = _statusOf(isActive, c);

    return InkWell(
      // **点一行 = 设为首选**（回到 2026-10-18 之前的口径）。
      //
      // 曾经改成"点一行立刻重连"，用户当场否掉："当前连接点击弹框选择连接方式
      // 直接连接就挺好啊……干嘛非要在队列上点？"——对：队列是**顺序与清单**，
      // 在逐行点击上挂"立刻断当前连接"这种副作用，会在管理偏好时不断打断连接。
      // 所以"换一条并立刻连"归顶部那块，「重连」归它右边的图标，这里只管顺序。
      onTap: () => _preferThis(context),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            // 拖动柄：队列的顺序就是拨号优先级，**拖比"点一下置顶"精确**
            // （用户原话："队列最好可以拖动换位置"）。
            //
            // **命中区 44×44**：图标本体只有 18px，而 `ReorderableDragStartListener`
            // 的手势范围就是它的 child 尺寸 —— 直接拿图标当柄等于让手指去戳一个
            // 1/3 指甲盖大小的东西（真机上拖不动就是这个原因）。
            ReorderableDragStartListener(
              index: index,
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: DshIcon(
                    'chevronsUpDown',
                    size: 18,
                    color: c.labelTertiary,
                  ),
                ),
              ),
            ),
            DshIcon(
              endpoint.kind == EndpointKind.direct ? 'link' : 'globe',
              size: 18,
              color: c.labelSecondary,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    endpointKindLabel(endpoint.kind),
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: c.labelPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _addressLine(),
                    maxLines: 2,
                    style: TextStyle(fontSize: 12, color: c.labelSecondary),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    status,
                    style: TextStyle(fontSize: 12, color: statusColor),
                  ),
                ],
              ),
            ),
            // **恒占位的勾位**（§7.9）：首选徽标与空位同宽 ——
            // 否则"选中才渲染"会让整行文字在置顶瞬间横移。
            SizedBox(
              width: 40,
              child: isFirst
                  ? Center(
                      child: Text(
                        '首选',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: c.accentBlue,
                        ),
                      ),
                    )
                  : null,
            ),
            SizedBox(
              width: 36,
              // **永远可点，包括正在按它连接的那一条**：以前这里在"点名连接中"
              // 会把整枚按钮禁用（连带删除），理由是"删了就没地方回落"。那是替用户
              // 做决定 —— 用户要删就删，回落自然落到表里下一条。
              // 取舍见 `.agents/notes/implemented/2026-11-01-plugin-page-owns-the-delete.md`
              child: IconButton(
                tooltip: '更多',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                onPressed: () => _onMore(context),
                icon: DshIcon('ellipsis', size: 18, color: c.labelSecondary),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 地址行：url + 连接器自报的名字（网卡名等）+ 来源。
  ///
  /// **来源不单独占一列**：选择类列表的行是「名称 / 其下标签组」+ 勾位
  /// （`AGENTS.md` §7.9），第三列会让整行在"手填/自动"之间横移。
  /// 它属于"这个地址是什么"的一部分，所以跟着地址走。
  String _addressLine() {
    final parts = <String>[endpoint.url];
    if (endpoint.label.isNotEmpty) parts.add(endpoint.label);
    if (endpoint.manual) parts.add('手填');
    return parts.join(' · ');
  }

  /// 状态文案与颜色。**全部来自真实拨号记录**，没有记录就说"还没试过"。
  ///
  /// 色板由参数给（与 `dsh_state_dot._solidColor` 同一条理由）：
  /// 这个方法是私有 helper，拿不到 `BuildContext`。
  (String, Color) _statusOf(bool isActive, DshColorTokens c) {
    if (app.requestedEndpoint?.id == endpoint.id) {
      return ('正在用这条连接…', c.accentBlue);
    }
    if (isActive) return ('当前连接', c.stateSuccess);
    final attempt = app.attemptOf(endpoint);
    if (attempt == null) return ('还没试过', c.labelCaption);
    if (attempt.ok) return ('拨通过', c.labelTertiary);
    final reason = attempt.reason?.isNotEmpty == true
        ? '：${attempt.reason}'
        : '';
    return ('拨不通$reason', c.error);
  }

  /// **点一行 = 设为首选**（只改顺序，不动当前连接）。
  Future<void> _preferThis(BuildContext context) async {
    final isFirst = app.endpoints.first.id == endpoint.id;
    if (isFirst) {
      _toast(context, '已经是首选');
      return;
    }
    await app.preferEndpoint(endpoint);
    if (!context.mounted) return;
    _toast(context, '已设为首选，下次自动连接时优先');
  }

  /// 行尾「⋯」：把这个端点**立刻连上**，或者删掉。
  ///
  /// "立刻连"放在这里而不是整行：整行已经是"设首选"，两种点击意图挤在同一行
  /// 会让人不敢点（用户原话见 [_EndpointRow] 的注释）。
  Future<void> _onMore(BuildContext context) async {
    final c = context.dshColors;
    final isActive =
        app.connection == ConnectionStateView.serving &&
        app.activeEndpoint?.id == endpoint.id;
    final action = await showDshSheet<String>(
      context: context,
      title: endpointKindLabel(endpoint.kind),
      body: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DshPickerRow(
            name: '现在用这条连',
            tags: [if (isActive) '已经在用这一条' else '会断开当前连接，只试这一条'],
            selected: isActive,
            icon: 'refresh',
            enabled: !isActive,
            onTap: () => Navigator.of(context).pop('connect'),
          ),
          DshPickerRow(
            // **删除对任何端点都一样**（用户原话："这玩意不是限制人家删除干嘛？他误删也是他自己的事"）：
            // 手填的直接从表里去掉；自报的进"已删除"集（否则下一次 `describe` 又加回来）。
            // 两条路都先确认，误删可在「已删除的端点」里恢复。
            name: '删除这个端点',
            tags: [
              endpoint.manual ? '手填的地址，删了就没了' : '删掉后连接器再报也不会加回来，可在「已删除的端点」里恢复',
            ],
            selected: false,
            icon: 'trash',
            onTap: () => Navigator.of(context).pop('remove'),
          ),
        ],
      ),
    );
    if (action == null || !context.mounted) return;

    if (action == 'connect') {
      await _connectNow(context);
      return;
    }
    if (action == 'prefer') {
      await _preferThis(context);
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: c.layer1,
        title: const Text('删除这个端点？'),
        content: Text(
          '${_addressLine()}\n\n'
          '${endpoint.manual ? '手填的这条地址会从手机里移除。' : '它会从列表里移除，也不会被连接器自动加回来；'
                    '之后可以在「已删除的端点」里恢复。'}\n\n'
          '不影响配对 —— 凭据还在，随时可以手填地址加回来。',
          style: const TextStyle(fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text('删除', style: TextStyle(color: c.error)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await app.removeEndpoint(endpoint);
    if (!context.mounted) return;
    _toast(context, '已删除');
  }

  /// **用这个端点立刻连接**（点名）。
  ///
  /// 失败会自动回到自动队列 —— 所以 toast 要**说清发生了什么**，
  /// 而不是只报"失败"：用户得知道"我选的那条没通，现在的连接是怎么来的"。
  Future<void> _connectNow(BuildContext context) async {
    if (app.onReconnect == null) {
      _toast(context, '这条连接不支持点名拨号');
      return;
    }
    final label = endpointKindLabel(endpoint.kind);
    _toast(context, '正在用「$label」连接…');
    final ok = await app.useEndpointNow(endpoint);
    if (!context.mounted) return;
    if (ok) {
      _toast(context, '已连上「$label」');
      return;
    }
    final reason = app.endpointRequestResult?.reason;
    _toast(
      context,
      reason == null || reason.isEmpty
          ? '这条没连上，已回到自动选择'
          : '这条没连上（$reason），已回到自动选择',
    );
  }

  void _toast(
    BuildContext context,
    String message, {
    DshToastKind kind = DshToastKind.info,
  }) => DshToast.show(context, message, kind: kind);
}

/// 「已隐藏」—— 用户删掉的自报端点。
///
/// **必须有个地方看得见**：删掉之后连接器每次连上都会再报它，
/// 我们只是把它挡在表外；不显示的话用户会以为"删了但还在"，
/// 也没法反悔。
class _HiddenEndpoints extends StatelessWidget {
  const _HiddenEndpoints({required this.app});

  final AppModel app;

  @override
  Widget build(BuildContext context) {
    final c = context.dshColors;
    final hidden = app.hiddenEndpointIds;
    if (hidden.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: InkWell(
        onTap: () async {
          final id = await showDshSheet<String>(
            context: context,
            title: '已删除的端点（${hidden.length}）',
            body: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final url in hidden)
                  DshPickerRow(
                    name: url,
                    tags: const ['点一下恢复'],
                    selected: false,
                    icon: 'unarchive',
                    onTap: () => Navigator.of(context).pop(url),
                  ),
              ],
            ),
          );
          if (id == null) return;
          await app.unhideEndpoint(id);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: Text(
            '已删除 ${hidden.length} 条端点 · 点这里恢复',
            style: TextStyle(fontSize: 12, color: c.labelTertiary),
          ),
        ),
      ),
    );
  }
}

/// 「+ 添加端点」—— 手填一个地址。
///
/// ## 校验在这里，不在 `data/`
///
/// 允许什么地址是**安全边界**（`core/endpoint.dart` 的 `checkedRelayUri`：
/// 公网必须 wss、明文只限非公网）。`AppModel.addManualEndpoint` 只存值 ——
/// 两处各判一遍就会漂。
///
/// **直连只收 `ws://`**：电脑侧监听面刻意不终结 TLS（`connector/src/transport/
/// listener.ts` 的"不终结 TLS"），所以直连地址就是明文；写成 `wss://` 反而拨不通。
class _AddEndpointButton extends StatelessWidget {
  const _AddEndpointButton({required this.app});

  final AppModel app;

  @override
  Widget build(BuildContext context) {
    final c = context.dshColors;
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: () => _add(context),
        icon: DshIcon('plus', size: 16, color: c.accentBlue),
        label: const Text('添加端点'),
      ),
    );
  }

  Future<void> _add(BuildContext context) async {
    final added = await showAddEndpointDialog(context);
    if (added == null || !context.mounted) return;
    // 用户勾了"公网明文"的确认：**先记下来**，否则下一次换票会被地址边界拒
    // （`net.allow_plaintext_public`，见 `AppModel.allowPlaintextPublic`）。
    if (added.allowPlaintextPublic) {
      await app.setAllowPlaintextPublic(true);
      if (!context.mounted) return;
    }
    await app.addManualEndpoint(added.endpoint);
    if (!context.mounted) return;
    DshToast.show(context, '已添加，下次重连会试它');
  }
}

class _ErrorLogPrefRow extends StatefulWidget {
  const _ErrorLogPrefRow({required this.log, required this.onTap});

  final ErrorLog log;
  final VoidCallback onTap;

  @override
  State<_ErrorLogPrefRow> createState() => _ErrorLogPrefRowState();
}

class _ErrorLogPrefRowState extends State<_ErrorLogPrefRow> {
  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    widget.log.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.log.removeListener(_onChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.log.length;
    return _PrefRow(
      icon: 'warning',
      label: '诊断与报错日志',
      value: count == 0 ? '无报错' : '$count 条记录',
      onTap: widget.onTap,
    );
  }
}

class _ErrorLogSheet extends StatefulWidget {
  const _ErrorLogSheet({
    required this.log,
    required this.app,
    required this.autoUploadEnabled,
    this.lastUploadedAtMs,
    this.lastUploadError,
    this.onUpload,
    this.onClear,
  });

  final ErrorLog log;
  final AppModel app;
  final bool autoUploadEnabled;
  final int? Function()? lastUploadedAtMs;
  final String? Function()? lastUploadError;
  final Future<bool> Function()? onUpload;
  final Future<void> Function()? onClear;

  @override
  State<_ErrorLogSheet> createState() => _ErrorLogSheetState();
}

class _ErrorLogSheetState extends State<_ErrorLogSheet> {
  bool _busy = false;
  final Set<String> _expandedIds = <String>{};

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    widget.log.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.log.removeListener(_onChanged);
    super.dispose();
  }

  Future<void> _copyReport() async {
    final report = widget.log.formatTextReport(
      appVersion: kAppVersion,
      dshVersion: widget.app.dshVersion,
      connectionState: connectionLabel(widget.app.connection),
      connectionDiagnosis: widget.app.connectionDiagnosis,
      wireBadCount: WireDiagnostics.badCount,
    );
    await Clipboard.setData(ClipboardData(text: report));
    if (!mounted) return;
    DshToast.show(context, '已复制完整诊断报告');
  }

  Future<void> _upload() async {
    final fn = widget.onUpload;
    if (fn == null || _busy) return;
    setState(() => _busy = true);
    try {
      final ok = await fn();
      if (!mounted) return;
      DshToast.show(
        context,
        ok ? '报错日志已上传' : '上传失败，请稍后再试',
        kind: ok ? DshToastKind.info : DshToastKind.error,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clear() async {
    final fn = widget.onClear;
    if (fn != null) {
      await fn();
    } else {
      widget.log.clear();
    }
    if (!mounted) return;
    DshToast.show(context, '已清空本地报错日志');
  }

  @override
  Widget build(BuildContext context) {
    final c = context.dshColors;
    final entries = widget.log.entries.reversed.toList(growable: false);
    final pending = widget.log.pendingUpload.length;
    final uploadedAt = widget.lastUploadedAtMs?.call();
    final uploadError = widget.lastUploadError?.call();
    String uploadHint;
    if (!widget.autoUploadEnabled) {
      uploadHint = '仅本地收集（未配置自动上传地址）';
    } else if (uploadedAt != null) {
      final t = DateTime.fromMillisecondsSinceEpoch(uploadedAt);
      final ts =
          '${t.hour.toString().padLeft(2, '0')}:'
          '${t.minute.toString().padLeft(2, '0')}:'
          '${t.second.toString().padLeft(2, '0')}';
      uploadHint = '最近上传 $ts（待传 $pending 条）';
    } else {
      uploadHint = '自动上传已开启（有报错将后台上报）';
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.only(
            bottom: uploadError != null && uploadError.isNotEmpty ? 4 : 10,
          ),
          child: Text(
            '$uploadHint · 协议异常 ${WireDiagnostics.badCount}',
            style: TextStyle(fontSize: 12, color: c.labelSecondary),
          ),
        ),
        if (uploadError != null && uploadError.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              '最近上报失败：$uploadError',
              style: TextStyle(fontSize: 11.5, color: c.stateError),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: _copyReport,
              icon: DshIcon('copy', size: 14, color: c.labelPrimary),
              label: const Text('复制报告'),
            ),
            if (widget.autoUploadEnabled && widget.onUpload != null)
              OutlinedButton.icon(
                onPressed: _busy ? null : _upload,
                icon: DshIcon('refresh', size: 14, color: c.accentBlue),
                label: Text(_busy ? '上传中…' : '立即上传'),
              ),
            if (entries.isNotEmpty)
              OutlinedButton.icon(
                onPressed: _clear,
                icon: DshIcon('trash', size: 14, color: c.stateError),
                label: Text('清空', style: TextStyle(color: c.stateError)),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (entries.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Center(
              child: Text(
                '暂无异常或报错记录',
                style: TextStyle(fontSize: 13, color: c.labelTertiary),
              ),
            ),
          )
        else
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 360),
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: entries.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (context, index) {
                final e = entries[index];
                final time = DateTime.fromMillisecondsSinceEpoch(e.timestampMs);
                final hh = time.hour.toString().padLeft(2, '0');
                final mm = time.minute.toString().padLeft(2, '0');
                final ss = time.second.toString().padLeft(2, '0');
                final expanded = _expandedIds.contains(e.id);
                return InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: e.detail.isEmpty
                      ? null
                      : () => setState(() {
                          if (expanded) {
                            _expandedIds.remove(e.id);
                          } else {
                            _expandedIds.add(e.id);
                          }
                        }),
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: c.layer2,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: c.borderL2),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              '[${e.category}] $hh:$mm:$ss',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: e.category == 'crash'
                                    ? c.stateError
                                    : c.labelSecondary,
                              ),
                            ),
                            if (e.count > 1)
                              Text(
                                ' · ×${e.count}',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: c.labelTertiary,
                                ),
                              ),
                            const Spacer(),
                            if (e.uploaded)
                              Text(
                                '已上传',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: c.stateSuccess,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          e.message,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: c.labelPrimary,
                          ),
                        ),
                        if (expanded && e.detail.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          SelectableText(
                            e.detail,
                            style: TextStyle(
                              fontSize: 11,
                              color: c.labelSecondary,
                            ),
                          ),
                        ] else if (e.detail.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              '点击查看堆栈详情',
                              style: TextStyle(
                                fontSize: 11,
                                color: c.labelTertiary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}
