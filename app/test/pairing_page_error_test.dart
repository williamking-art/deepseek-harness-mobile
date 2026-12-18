/// 配对页的**失败必须说出来**。
///
/// 2026-10-28 真机：扫了码点「连接电脑」，页面 2 秒后回到原样 —— 不弹、不连、没有原因。
/// 根因是换票走 `http.Client`，它抛的是 `SocketException` / `TimeoutException`
/// （Android 的明文拦截就是 `SocketException … errno = 103`），而页面只捕获
/// `ProtocolException` / `TransportException`，于是异常从异步里溜走、界面毫无反应。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_mobile/core/crypto.dart';
import 'package:dsh_mobile/core/pairing.dart';
import 'package:dsh_mobile/core/pairing_client.dart';
import 'package:dsh_mobile/theme/dsh_theme.dart';
import 'package:dsh_mobile/ui/pairing_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_pc.dart';

/// 一份形状合法的 v2 载荷（真值取自 `pairing_vectors_test.dart` 的 good 样本）。
String _payload({String relay = 'wss://relay.example/ws/connector'}) =>
    jsonEncode({
      'v': 2,
      'relay': relay,
      'pcId': 'conn-1',
      'pcPubEd': 'aa' * 32,
      'pcPubDh': 'bb' * 32,
      'offerId': 'abL3sSH5gLJpTBBsqPUzJg',
      'code': 'zyXWvUTSrqPONMLKjihgfe',
    });

Widget _page({required HttpSender send}) => MaterialApp(
  theme: DshTheme.dark(),
  home: PairingPage(
    onSave: (_) async {},
    onPaired: (_) async {},
    send: send,
    transportFor: (String _) => throw StateError('还没到建传输那一步'),
  ),
);

void main() {
  testWidgets('添加电脑时系统返回只取消本次配对', (tester) async {
    var cancelled = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.dark(),
        home: PairingPage(
          onCancel: () => cancelled++,
          onSave: (_) async => fail('尚未确认配对'),
          onPaired: (_) async => fail('不应切换电脑'),
          send: (_) async => fail('不应发起请求'),
          transportFor: (_) => fail('不应建立连接'),
        ),
      ),
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(cancelled, 1);
  });

  for (final direct in [false, true]) {
    testWidgets('公网明文${direct ? "直连" : "中转"}：取消或返回都不能发出请求', (tester) async {
      final attempts = <String>[];
      final qr = jsonDecode(_payload()) as Map<String, Object?>;
      const address = 'ws://public.example:8787';
      if (direct) {
        qr['lan'] = [address];
      } else {
        qr['relay'] = address;
      }
      await tester.pumpWidget(
        MaterialApp(
          theme: DshTheme.dark(),
          home: PairingPage(
            allowInsecurePublic: true,
            onSave: (_) async {},
            onPaired: (_) async {},
            send: (call) async {
              attempts.add('http');
              return const HttpResult(status: 409, body: '{}');
            },
            transportFor: (_) {
              attempts.add('direct');
              throw StateError('模拟直接拨号');
            },
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), jsonEncode(qr));
      for (final action in ['取消', '返回', '允许并连接']) {
        await tester.tap(find.text('连接电脑'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.textContaining(address),
          ),
          findsOneWidget,
        );
        expect(attempts, isEmpty);
        if (action == '返回') {
          await tester.binding.handlePopRoute();
        } else {
          await tester.tap(find.text(action));
        }
        await tester.pumpAndSettle();
      }
      expect(attempts, [direct ? 'direct' : 'http']);
    });
  }

  testWidgets('回执立即保存，保存失败重试同一份凭据，双击不会重复提交或建连', (tester) async {
    await tester.binding.setSurfaceSize(const Size(640, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final seed = 'a1' * 32;
    final pcKeys = await deriveIdentity(seed);
    final qr = jsonDecode(_payload()) as Map<String, Object?>;
    qr['pcPubEd'] = pcKeys.sign.publicKeyHex;
    qr['pcPubDh'] = pcKeys.dh.publicKeyHex;
    final offer = PairingOffer.fromQrPayload(jsonEncode(qr));
    late FakePc pc;
    final saves = <PairingResult>[];
    final pending = Completer<void>();
    var starts = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: DshTheme.dark(),
        home: PairingPage(
          onCancel: () => fail('保存期间不能返回'),
          onSave: (result) async {
            saves.add(result);
            if (saves.length == 1) throw StateError('private-storage-error');
            await pending.future;
          },
          onPaired: (result) async {
            starts++;
            if (starts == 1) throw StateError('启动失败');
          },
          send: (call) async {
            final body = jsonDecode(call.body!) as Map<String, Object?>;
            pc = FakePc(
              pcSeedHex: seed,
              offer: offer,
              candidate: PairingCandidate(
                offerId: offer.offerId,
                devPubEdHex: body['devPubEd']! as String,
                devPubDhHex: body['devPubDh']! as String,
                name: body['name']! as String,
              ),
            );
            return const HttpResult(
              status: 201,
              body: '{"ticket":"ticket","expiresAt":7}',
            );
          },
          transportFor: (_) => pc,
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), jsonEncode(qr));
    await tester.tap(find.text('连接电脑'));
    await tester.pumpAndSettle();

    void doublePress(String label) {
      final press = tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, label))
          .onPressed!;
      press();
      press();
    }

    doublePress('确认并配对');
    await tester.pumpAndSettle();
    expect(saves, hasLength(1));
    expect(find.text('配对成功'), findsNothing);
    expect(find.textContaining('private-storage-error'), findsNothing);
    expect(find.textContaining('未能保存'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('放弃保存？'), findsOneWidget);
    await tester.tap(find.text('留下重试'));
    await tester.pumpAndSettle();
    doublePress('重试保存');
    await tester.pumpAndSettle();
    expect(saves, hasLength(2));
    expect(saves.first, same(saves.last));
    expect(find.text('完成'), findsNothing);
    expect(find.text('扫一扫'), findsNothing);
    expect(
      tester.widget<IconButton>(find.byType(IconButton)).onPressed,
      isNull,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('放弃保存？'), findsNothing);
    expect(saves, hasLength(2));
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('配对成功'), findsOneWidget);
    expect(starts, 0);
    doublePress('完成');
    await tester.pumpAndSettle();
    expect(starts, 1);
    expect(find.textContaining('启动连接失败'), findsOneWidget);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(starts, 2);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '完成'))
          .onPressed,
      isNull,
    );
    expect(saves, hasLength(2));
    expect(
      pc.lines.where((line) => line.contains('pair-commit')),
      hasLength(1),
    );
  });

  testWidgets('换票抛 SocketException（明文被拦）→ 页面显示原因，不是静默', (tester) async {
    await tester.pumpWidget(
      _page(
        send: (HttpCall call) async =>
            throw const SocketException('Software caused connection abort'),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), _payload());
    await tester.tap(find.text('连接电脑'));
    await tester.pump();
    await tester.pumpAndSettle();

    // 判据是**用户看得见**：文案带"配对没走通"，而不是只剩一个空页面。
    expect(find.textContaining('配对没走通'), findsOneWidget);
    expect(
      find.textContaining('Software caused connection abort'),
      findsOneWidget,
    );
  });

  testWidgets('中转拒绝（401/409）→ 显示协议给的那句，并带错误码', (tester) async {
    await tester.pumpWidget(
      _page(
        send: (HttpCall call) async => const HttpResult(
          status: 409,
          body: '{"error":"pairing-unavailable"}',
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), _payload());
    await tester.tap(find.text('连接电脑'));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.textContaining('重新出码'), findsOneWidget, reason: '原因要说人话');
    expect(
      find.textContaining('protocol/not-paired'),
      findsOneWidget,
      reason: '错误码带上',
    );
  });
}
