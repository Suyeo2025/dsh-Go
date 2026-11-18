// The drawer aligned with DSH Web (plan/design/drawer-web-parity.md), with
// this app's folders kept on every platform:
// * folders head every layout alike — 置顶, the folders, then the groups — a
//   filed conversation shows only in its folder; folding and order are the
//   folder's own, so both views agree; iOS has every folder entry;
// * 展开其余 N 个对话 / 收起 (5 at a time; rows that need you always show);
// * a group header's + and ⋯ while open; 工作区 with 添加工作区;
// * 按工作区树: registered workspaces nested 12 in per level, before the
//   parent's own rows;
// * the sort: 最近更新 / 手动排序 / 创建时间, 手动排序 starting from the
//   order on screen.
//
//   flutter test test/drawer/web_parity_test.dart

import 'package:dsh_app/platform/platform_caps.dart';
import 'package:dsh_app/state/drawer_view_state.dart';
import 'package:dsh_app/state/workspaces_state.dart';
import 'package:dsh_app/ui/shell/drawer/folder_header.dart';
import 'package:dsh_app/ui/shell/drawer/folder_sheets.dart';
import 'package:dsh_app/ui/shell/drawer/session_tile.dart';
import 'package:dsh_app/ui/shell/drawer/swipe_actions.dart';
import 'package:dsh_app/ui/shell/drawer/workspace_header.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart';
import 'sm_ui_support.dart';
import 'support.dart';

/// s1..s4, newest first; 工作 holds s2 and s3; s1 is pinned.
final _sessions = [for (var i = 1; i <= 4; i++) smSession('s$i', age: Duration(minutes: i))];

const _folders = [
  DrawerFolder(id: 'f1', name: '工作', tint: 0, sessionIds: ['s2', 's3']),
];

RecordingWorkspaces _registry({List<Workspace>? workspaces}) => RecordingWorkspaces(
  WorkspacesState(
    status: WorkspacesStatus.ready,
    pinnedSessionIds: const ['s1'],
    workspaces:
        workspaces ??
        [
          smWorkspace('w1', ['s1', 's2', 's3', 's4']),
        ],
  ),
);

int _count(String id) => find.text('T-$id').evaluate().length;

double _y(WidgetTester tester, Finder f) => tester.getTopLeft(f).dy;

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  group('folders in every layout', () {
    for (final ios in [true, false]) {
      testWidgets('${ios ? 'iOS' : 'Android'}: 按工作区 lists the folder first; its members only there', (tester) async {
        debugRemoteOnlyOverride = ios;
        addTearDown(() => debugRemoteOnlyOverride = null);
        await pumpSmList(
          tester,
          sessions: _sessions,
          workspaces: _registry(),
          view: const DrawerView(loaded: true, layout: DrawerLayout.tree, folders: _folders),
        );
        expect(find.byType(DrawerFolderHeader), findsOneWidget);
        expect(find.text(ios ? '对话分类' : '文件夹'), findsOneWidget);
        if (ios) {
          expect(find.byType(WorkspaceHeader), findsNothing);
          expect(find.text('按工作区'), findsNothing);
          expect(_y(tester, smTitle('s1')), lessThan(_y(tester, find.byType(DrawerFolderHeader))));
        } else {
          expect(_y(tester, find.byType(DrawerFolderHeader)), lessThan(_y(tester, find.text('W-w1'))));
        }
        for (final id in ['s1', 's2', 's3', 's4']) {
          expect(_count(id), 1, reason: '$id shows once');
        }
        if (!ios) {
          // Android still has its existing workspace-group presentation.
          expect(_y(tester, smTitle('s3')), lessThan(_y(tester, find.text('W-w1'))));
          expect(_y(tester, smTitle('s1')), greaterThan(_y(tester, find.text('W-w1'))));
          expect(find.descendant(of: find.byType(WorkspaceHeader), matching: find.text('2')), findsOneWidget);
        }
        // Swipe keys: 置顶 / 文件夹 / 归档.
        final swipe = tester.widget<SwipeActions>(
          find.ancestor(of: smTitle('s4'), matching: find.byType(SwipeActions)),
        );
        expect(swipe.onFolder, isNotNull);
      });
    }

    testWidgets('a folder made in 单列表 shows in 按工作区; folding is one state for both', (tester) async {
      debugRemoteOnlyOverride = true;
      addTearDown(() => debugRemoteOnlyOverride = null);
      // 学习 (closed) holds s4, as made in 单列表.
      final container = await pumpSmList(
        tester,
        sessions: _sessions,
        workspaces: _registry(),
        view: const DrawerView(
          loaded: true,
          folders: [
            DrawerFolder(id: 'f2', name: '学习', collapsed: true, sessionIds: ['s4']),
          ],
        ),
      );
      expect(find.widgetWithText(DrawerFolderHeader, '学习'), findsOneWidget);
      expect(_count('s4'), 0, reason: 'folded in 单列表');
      expect(find.text('按工作区'), findsNothing);
      await tester.runAsync(() => container.read(drawerViewProvider.notifier).setLayout(DrawerLayout.tree));
      await _settle(tester);
      expect(container.read(drawerViewProvider).layout, DrawerLayout.tree);
      expect(find.widgetWithText(DrawerFolderHeader, '学习'), findsOneWidget);
      expect(_count('s4'), 0, reason: 'still folded: the folder keeps its own state');
      await tester.tap(find.widgetWithText(DrawerFolderHeader, '学习'));
      await _settle(tester);
      expect(_count('s4'), 1);
      // Folder order is the folder list's, in both layouts.
      final headers = [
        for (final e in find.byType(DrawerFolderHeader).evaluate()) (e.widget as DrawerFolderHeader).folder.name,
      ];
      await tester.runAsync(() => container.read(drawerViewProvider.notifier).setLayout(DrawerLayout.time));
      await _settle(tester);
      expect([
        for (final e in find.byType(DrawerFolderHeader).evaluate()) (e.widget as DrawerFolderHeader).folder.name,
      ], headers);
      expect(_count('s4'), 1, reason: 'opened in 按工作区, open here too');
    });

    testWidgets('iOS: list options keep categories and only effective sorts, workspace editing stays in scope', (
      tester,
    ) async {
      debugRemoteOnlyOverride = true;
      addTearDown(() => debugRemoteOnlyOverride = null);
      SharedPreferences.setMockInitialValues(storedView(const DrawerView(loaded: true, folders: _folders)));
      await tester.pumpWidget(
        goldenApp(
          brightness: Brightness.light,
          home: const Scaffold(body: DrawerViewSheet()),
        ),
      );
      await tester.pump();
      for (final t in ['新建分类', '管理分类', '最近更新', '创建时间']) {
        expect(find.text(t), findsOneWidget, reason: t);
      }
      expect(find.text('添加工作区'), findsNothing, reason: 'workspace management belongs to the scope picker');
      expect(find.text('手动排序'), findsNothing, reason: 'all-workspace browsing has no meaningful drag scope');
      expect(find.text('按工作区'), findsNothing, reason: 'native browsing no longer exposes competing layouts');
    });
  });

  group('展开其余', () {
    final many = [for (var i = 1; i <= 12; i++) smSession('m$i', age: Duration(minutes: i))];
    RecordingWorkspaces registry() => RecordingWorkspaces(
      WorkspacesState(
        status: WorkspacesStatus.ready,
        workspaces: [
          smWorkspace('w1', [for (final s in many) s.sessionId]),
        ],
      ),
    );
    List<String> shown() => [
      for (var i = 1; i <= 12; i++)
        if (find.text('T-m$i').evaluate().isNotEmpty) 'm$i',
    ];

    testWidgets('5 at first; each tap 5 more; then 收起', (tester) async {
      await pumpSmList(
        tester,
        sessions: many,
        workspaces: registry(),
        view: const DrawerView(loaded: true, layout: DrawerLayout.tree),
      );
      expect(shown(), ['m1', 'm2', 'm3', 'm4', 'm5']);
      await tester.tap(find.text('展开其余 7 个对话'));
      await _settle(tester);
      expect(shown(), hasLength(10));
      await tester.tap(find.text('展开其余 2 个对话'));
      await _settle(tester);
      await tester.scrollUntilVisible(find.text('收起'), 200);
      expect(shown(), hasLength(12));
      await tester.tap(find.text('收起'));
      await _settle(tester);
      await tester.scrollUntilVisible(find.text('展开其余 7 个对话'), -200);
      expect(shown(), hasLength(5));
    });

    testWidgets('a row that needs you shows even past the five', (tester) async {
      final withRunning = [...many]..[7] = smSession('m8', running: true, age: const Duration(minutes: 8));
      await pumpSmList(
        tester,
        sessions: withRunning,
        workspaces: registry(),
        view: const DrawerView(loaded: true, layout: DrawerLayout.tree),
      );
      expect(shown(), ['m1', 'm2', 'm3', 'm4', 'm5', 'm6', 'm7', 'm8']);
      expect(find.text('展开其余 4 个对话'), findsOneWidget);
    });
  });

  group('the group header', () {
    testWidgets('open: + starts a chat there, ⋯ offers 重命名 / 移除; folded: neither', (tester) async {
      final container = await pumpSmList(
        tester,
        sessions: _sessions,
        workspaces: _registry(),
        view: const DrawerView(loaded: true, layout: DrawerLayout.tree),
      );
      // 工作区, with 添加工作区.
      expect(find.byKey(const ValueKey('ws-add')), findsOneWidget);
      expect(find.byKey(const ValueKey('ws-new-chat')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ws-more')));
      await _settle(tester);
      expect(find.text('重命名工作区'), findsOneWidget);
      expect(find.text('移除工作区'), findsOneWidget);
      await tester.tapAt(const Offset(5, 5));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('ws-new-chat')));
      await _settle(tester);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      expect(container.read(workspacePrefsProvider).selected, 'w1');
      // Folded: no keys.
      await tester.runAsync(() => container.read(workspacePrefsProvider.notifier).select(null));
      await _settle(tester);
      await tester.tap(find.text('W-w1'));
      await _settle(tester);
      expect(find.byKey(const ValueKey('ws-new-chat')), findsNothing);
      expect(find.byKey(const ValueKey('ws-more')), findsNothing);
    });
  });

  testWidgets('按工作区树: nested 12 in per level, before the parent\'s own rows', (tester) async {
    await pumpSmList(
      tester,
      sessions: _sessions,
      workspaces: _registry(
        workspaces: [
          Workspace(workspaceId: 'code', path: '/root/code', title: 'W-code', sessionIds: const ['s4']),
          Workspace(workspaceId: 'app', path: '/root/code/app', title: 'W-app', sessionIds: const ['s3']),
        ],
      ),
      view: const DrawerView(loaded: true, layout: DrawerLayout.nested),
    );
    final code = tester.widget<WorkspaceHeader>(find.widgetWithText(WorkspaceHeader, 'W-code'));
    final app = tester.widget<WorkspaceHeader>(find.widgetWithText(WorkspaceHeader, 'W-app'));
    expect(code.indent, 0);
    expect(app.indent, 12);
    expect(_y(tester, find.text('W-app')), lessThan(_y(tester, smTitle('s4'))));
    final row = tester.widget<SessionTile>(find.ancestor(of: smTitle('s3'), matching: find.byType(SessionTile)));
    expect(row.indent, SessionTile.folderIndent + 12);
  });

  testWidgets('手动排序 starts from the order on screen', (tester) async {
    SharedPreferences.setMockInitialValues(storedView(const DrawerView(loaded: true, layout: DrawerLayout.tree)));
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        overrides: [
          drawerScopeProvider.overrideWithValue(DrawerScope(sessions: _sessions, bots: const [], scoped: false)),
          workspacesProvider.overrideWith(_registry),
        ],
        home: const Scaffold(body: DrawerViewSheet()),
      ),
    );
    await tester.pump();
    final container = ProviderScope.containerOf(tester.element(find.byType(DrawerViewSheet)));
    await tester.tap(find.text('手动排序'));
    await _settle(tester);
    final view = container.read(drawerViewProvider);
    expect(view.sort, DrawerSort.manual);
    // As on screen: pinned s1 first, then newest first.
    expect(view.manualOrder['w1'], ['s1', 's2', 's3', 's4']);
  });
}
