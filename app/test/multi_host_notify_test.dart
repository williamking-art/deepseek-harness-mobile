/// 多电脑共享 NotifyPort 协同与通知隔离回归测试。
library;

import 'dart:async';

import 'package:dsh_mobile/core/connection.dart';
import 'package:dsh_mobile/core/job.dart';
import 'package:dsh_mobile/core/notify.dart';
import 'package:dsh_mobile/core/sync_client.dart';
import 'package:dsh_mobile/data/app_model.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_sync_client.dart';

class _MultiNotifyPort implements NotifyPort {
  _MultiNotifyPort({required this.granted});

  bool granted;
  bool keepAlive = false;
  int startKeepAliveCalls = 0;
  int stopKeepAliveCalls = 0;
  final List<AttentionNotice> shown = <AttentionNotice>[];
  final List<int> cancelled = <int>[];
  final _approvals = StreamController<NotifyApproval>.broadcast();

  void emitApproval(NotifyApproval action) => _approvals.add(action);

  @override
  Stream<NotifyApproval> get approvals => _approvals.stream;

  @override
  Future<void> cancel(int id) async {
    cancelled.add(id);
    shown.removeWhere((n) => n.id == id);
  }

  @override
  Future<void> cancelAll() async {
    shown.clear();
  }

  @override
  Future<void> close() async {
    await _approvals.close();
  }

  @override
  Future<void> openChannelSettings() async {}

  @override
  Future<bool> requestPermission() async => granted;

  @override
  Future<bool> show(AttentionNotice notice) async {
    if (!granted) return false;
    shown.removeWhere((n) => n.id == notice.id);
    shown.add(notice);
    return true;
  }

  @override
  Future<void> startKeepAlive({required String title, required String text}) async {
    keepAlive = true;
    startKeepAliveCalls += 1;
  }

  @override
  Future<NotifyStatus> status() async =>
      NotifyStatus(granted: granted, keepAlive: keepAlive);

  @override
  Future<void> stopKeepAlive() async {
    keepAlive = false;
    stopKeepAliveCalls += 1;
  }
}

class _NotifyTestClient extends FakeSyncClient {
  _NotifyTestClient(this._state);

  ConnectionState _state;
  final _states = StreamController<ConnectionState>.broadcast();
  final _jobs = StreamController<JobFrame>.broadcast();
  final _deltas = StreamController<SessionDelta>.broadcast();
  final List<(String method, Map<String, Object?> params)> calls = [];

  void setConnection(ConnectionState next) {
    _state = next;
    _states.add(next);
  }

  void emitJob(JobFrame frame) => _jobs.add(frame);

  void emitDelta(SessionDelta delta) => _deltas.add(delta);

  @override
  ConnectionState get state => _state;

  @override
  Stream<ConnectionState> get connection => _states.stream;

  @override
  Stream<JobFrame> get jobUpdates => _jobs.stream;

  @override
  Stream<SessionDelta> sessionUpdates(String sid) => _deltas.stream;

  @override
  Future<void> start() async {}

  @override
  Future<void> reconnect() async {}

  @override
  Future<void> setAppState(AppState state) async {}

  @override
  Future<void> unsubscribe(String sid) async {}

  @override
  Future<void> close() async {
    await _states.close();
    await _jobs.close();
    await _deltas.close();
  }

  @override
  Future<T> call<T>(
    String method,
    Map<String, Object?> params, {
    String? requestId,
  }) async {
    calls.add((method, params));
    if (method == 'session.list') {
      return <String, Object?>{
            'sessions': <Object?>[
              <String, Object?>{
                'sid': 's1',
                'updatedAt': 1000,
                'running': false,
                'blank': false,
                'subagent': false,
                'cwd': '/tmp',
              },
            ],
          }
          as T;
    }
    if (method == 'job.list') {
      return <String, Object?>{'jobs': const <Object?>[]} as T;
    }
    return <String, Object?>{} as T;
  }
}

void main() {
  test('多机共享 NotifyPort 时保活互不误杀、后台切走后仍可提醒且不重复建任务通知', () async {
    final notify = _MultiNotifyPort(granted: true);
    final clientA = _NotifyTestClient(ConnectionState.serving);
    final clientB = _NotifyTestClient(ConnectionState.closed);

    late AppModel hostA;
    late AppModel hostB;
    bool otherKeepAliveFor(AppModel self) {
      if (identical(self, hostA)) return hostB.wantsKeepAlive;
      return hostA.wantsKeepAlive;
    }

    hostA = AppModel(
      client: clientA,
      notify: notify,
      ownsNotifyLifecycle: false,
      noticeScope: 'host-a',
      otherHostsKeepAlive: () => otherKeepAliveFor(hostA),
    );
    hostB = AppModel(
      client: clientB,
      notify: notify,
      ownsNotifyLifecycle: false,
      noticeScope: 'host-b',
      otherHostsKeepAlive: () => otherKeepAliveFor(hostB),
    );
    addTearDown(() async {
      hostA.dispose();
      hostB.dispose();
      await notify.close();
    });

    await hostA.start();
    await hostB.start();
    await hostA.refreshSessionRows();
    await hostB.refreshSessionRows();
    await hostA.openSession('s1');
    await hostB.openSession('s1');

    // 切到后台：hostA 在 serving 状态开启保活；hostB 处于断开态但检测到 hostA 需要保活，不得 stopKeepAlive
    hostA.setAppForeground(false);
    await Future<void>.delayed(Duration.zero);
    expect(notify.keepAlive, isTrue);
    expect(notify.startKeepAliveCalls, 1);

    hostB.setAppForeground(false);
    await Future<void>.delayed(Duration.zero);
    expect(notify.keepAlive, isTrue, reason: 'hostB 不得关掉 hostA 持有的保活');
    expect(notify.stopKeepAliveCalls, 0);

    // 回到前台且用户正在看 hostB（hostA 为后台主机）：
    // hostA 即使 _currentSid == 's1' 也因为不是 activeHost 而照常弹出审批通知
    hostA.setAppForeground(true);
    hostB.setAppForeground(true);
    hostA.setActiveHost(false);
    hostB.setActiveHost(true);
    await Future<void>.delayed(Duration.zero);

    clientA.emitDelta(
      const SessionDelta(
        sid: 's1',
        events: [
          SessionEvent(
            itemId: 'i:apr-1',
            type: 'approval/asked',
            seq: 1,
            time: 1000,
            data: <String, Object?>{
              'id': 'apr-1',
              'toolName': 'bash',
              'callId': 'call-1',
              'reason': '允许执行脚本',
            },
          ),
          SessionEvent(
            itemId: 'm1',
            type: 'user/message',
            seq: 2,
            time: 1001,
            data: <String, Object?>{
              'id': 'm1',
              'source': <String, Object?>{'kind': 'user'},
              'content': [
                <String, Object?>{'type': 'text', 'text': '你好'},
              ],
            },
          ),
          SessionEvent(
            itemId: 'm2',
            type: 'user/message',
            seq: 3,
            time: 1002,
            data: <String, Object?>{
              'id': 'm2',
              'source': <String, Object?>{'kind': 'user'},
              'content': [
                <String, Object?>{'type': 'text', 'text': '继续'},
              ],
            },
          ),
        ],
        transient: <String, Object?>{},
      ),
    );
    await Future<void>.delayed(Duration.zero);

    final approvalNotices = notify.shown
        .where((n) => n.itemId == 'i:apr-1')
        .toList();
    expect(approvalNotices, hasLength(1));

    // 点击审批按钮：hostB 没有这一条，不得替 hostA 调用 cancel
    final cancelledBefore = notify.cancelled.length;
    notify.emitApproval(
      const NotifyApproval(itemId: 'i:apr-1', allowedOnce: true),
    );
    await Future<void>.delayed(Duration.zero);
    expect(
      clientA.calls.any((c) => c.$1 == 'interaction.respond'),
      isTrue,
    );
    expect(
      notify.cancelled.length,
      cancelledBefore,
      reason: '非宿主成员不应代删他人审批通知',
    );

    // 多个条目的会话里收到 1 条近期完成的后台任务 → 只贴 1 条通知（不再 N 倍重复）
    await hostA.refreshJobs('s1');
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    clientA.emitJob(
      JobOpened(
        jobId: 'job-1',
        row: JobRow(
          id: 'job-1',
          kind: 'exec',
          label: '构建脚本',
          status: 'completed',
          startedAt: nowMs - 2000,
          finishedAt: nowMs - 500,
          outputTotal: 1,
          sid: 's1',
        ),
        from: 0,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    final jobNotices = notify.shown
        .where((n) => n.title.contains('后台任务完成'))
        .toList();
    expect(jobNotices, hasLength(1));
  });
}
