// The header while the conversation's own turn has answered but its subagents
// or background jobs still work: the status line's words in place of the idle
// host label, and the jobs capsule with its count and its way into the job list.

import 'package:dsh_app/state/header_ongoing_state.dart';
import 'package:dsh_app/ui/chat/chat_header.dart';
import 'package:dsh_app/ui/chat/chat_screen.dart';
import 'package:dsh_app/ui/chat/header_jobs.dart';
import 'package:dsh_app/ui/chat/model_sheet.dart';
import 'package:dsh_app/ui/common/status_dot.dart';
import 'package:dsh_app/ui/features/jobs_page.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';

JobInfo _job(String id, {String status = 'running'}) =>
    JobInfo(id: id, kind: 'bash', label: 'npm run dev', status: status, startedAt: DateTime(2026, 11, 12, 10));

Future<void> _pumpHeader(WidgetTester tester, ChatHarness harness, {List<Override> extra = const []}) async {
  usePhoneView(tester);
  await tester.pumpWidget(
    testApp(
      Scaffold(
        body: Align(
          alignment: Alignment.topCenter,
          child: ChatHeader(
            title: '修复登录重复提交',
            status: const HeaderStatus(StatusTone.ok, '本机'),
            trailing: ModelChip(selection: testCatalog.defaultSelection, onSelected: (_) {}, grouped: true),
            onOpenDrawer: () {},
            onNewChat: () {},
          ),
        ),
      ),
      overrides: [...harness.overrides, ...extra],
    ),
  );
  await pumpFrames(tester);
}

void main() {
  setUpAll(loadTestFonts);

  group('headerOngoingLabel', () {
    test('nothing left running reads idle', () {
      expect(headerOngoingLabel(const HeaderOngoing()), isNull);
    });

    test('subagents only', () {
      expect(headerOngoingLabel(const HeaderOngoing(subagents: 2)), '进行中');
    });

    test('background jobs only', () {
      expect(headerOngoingLabel(const HeaderOngoing(jobs: 1)), '进行中');
    });

    test('both', () {
      expect(headerOngoingLabel(const HeaderOngoing(subagents: 1, jobs: 2)), '进行中');
    });
  });

  testWidgets('a running job puts its capsule in the header and opens the list', (tester) async {
    final harness = ChatHarness(
      session: 's1',
      jobs: [
        _job('j1'),
        _job('j2', status: 'stopping'),
      ],
    );
    await _pumpHeader(tester, harness);
    expect(find.byType(HeaderJobsKey), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.bySemanticsLabel('2 个后台任务运行中'), findsOneWidget);

    await tester.tap(find.byType(HeaderJobsKey));
    await pumpFrames(tester);
    expect(find.byType(JobsPage), findsOneWidget);
  });

  testWidgets('no live job leaves the header alone', (tester) async {
    final harness = ChatHarness(
      session: 's1',
      jobs: [_job('j1', status: 'completed')],
    );
    await _pumpHeader(tester, harness);
    // The piece is mounted but draws nothing.
    expect(find.byType(HeaderJobsKey), findsOneWidget);
    expect(find.text('0'), findsNothing);
    expect(find.textContaining('后台任务'), findsNothing);
  });

  testWidgets('the status line replaces the idle label while work goes on', (tester) async {
    usePhoneView(tester);
    mockClipboard(tester);
    final harness = ChatHarness(session: 's1');
    await tester.pumpWidget(
      testApp(
        const ChatScreen(),
        overrides: [
          ...harness.overrides,
          headerOngoingProvider.overrideWith((ref, id) => const HeaderOngoing(subagents: 1, jobs: 2)),
        ],
      ),
    );
    await pumpFrames(tester);
    expect(find.text('进行中'), findsOneWidget);
    expect(find.text('本机'), findsNothing);
  });

  testWidgets('an idle conversation keeps the host label', (tester) async {
    usePhoneView(tester);
    mockClipboard(tester);
    final harness = ChatHarness(session: 's1');
    await tester.pumpWidget(testApp(const ChatScreen(), overrides: harness.overrides));
    await pumpFrames(tester);
    expect(find.text('本机'), findsOneWidget);
  });
}
