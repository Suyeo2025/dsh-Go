// iOS uses one conversation browser, not the Web's layout selector.
// These are native-platform renders over anonymous in-memory data.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:dsh_app/platform/platform_caps.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/drawer_view_state.dart';
import 'package:dsh_app/state/workspaces_state.dart';
import 'package:dsh_app/ui/shell/drawer/folder_header.dart';
import 'package:dsh_app/ui/shell/drawer/folder_sheets.dart';
import 'package:dsh_app/ui/shell/drawer/layout_switch.dart';
import 'package:dsh_app/ui/shell/drawer/session_tile.dart';
import 'package:dsh_app/ui/shell/drawer/workspace_header.dart';
import 'package:dsh_app/ui/shell/home_shell.dart';
import 'package:dsh_app/ui/workspace/workspace_switcher.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart';
import '../support/english_preview.dart';
import '../workspace/support.dart';
import 'support.dart';

const _legacy = DrawerView(
  loaded: true,
  layout: DrawerLayout.nested,
  sort: DrawerSort.manual,
  collapsedWorkspaces: {'ws-1', 'ws-2'},
  manualOrder: {
    'ws-2': ['s6', 's2', 's1'],
  },
  folders: [
    DrawerFolder(id: 'f1', name: '运维', tint: 0, sessionIds: ['s3', 's4']),
    DrawerFolder(id: 'f2', name: '学习', tint: 5, collapsed: true, sessionIds: ['s7']),
  ],
);

Widget _shell({bool open = true}) => HomeShell(chatBuilder: (_) => const SizedBox.expand(), initiallyOpen: open);

List<Override> _data({bool scoped = false, DrawerView view = _legacy}) {
  SharedPreferences.setMockInitialValues(storedView(view));
  final host = FakeWorkspaceHost();
  for (final s in sampleSessions()) {
    host.seedSession(s.sessionId, s.title!, s.updatedAt, running: s.running);
  }
  host.seedWorkspace('/root/projects', title: '工程', sessionIds: ['s3', 's7']);
  host.seedWorkspace('/root/projects/app', title: '客户端', sessionIds: ['s1', 's2', 's4', 's6']);
  host.pinned = ['s2'];
  return workspaceOverrides(host, prefs: WorkspacePrefs(loaded: true, selected: scoped ? 'ws-2' : null));
}

ProviderContainer _container(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(HomeShell)));

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

Future<void> _before(WidgetTester tester) async {
  final c = _container(tester);
  addTearDown(c.read(activeConnectionProvider).value!.client.close);
  await _settle(tester);
  expect(find.byType(DrawerLayoutSwitch), findsNothing);
  expect(find.byType(WorkspaceHeader), findsNothing);
}

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  bool scoped = false,
  DrawerView view = _legacy,
  double width = 390,
  double textScale = 1,
}) async {
  await tester.runAsync(loadGoldenFonts);
  usePhoneSurface(tester);
  tester.view.physicalSize = Size(width * 2, 844 * 2);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    goldenApp(
      home: _shell(open: width < 1000),
      brightness: Brightness.light,
      overrides: _data(scoped: scoped, view: view),
    ),
  );
  await _before(tester);
  return _container(tester);
}

void _nativeTest(String name, WidgetTesterCallback body) => testWidgets(name, (tester) async {
  expect(isRemoteOnlyPlatform, isTrue);
  await body(tester);
}, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

void _nativeGolden(
  String name,
  Widget Function() home, {
  required List<Override> Function() overrides,
  required Future<void> Function(WidgetTester) before,
}) {
  for (final brightness in Brightness.values) {
    final mode = brightness == Brightness.dark ? 'dark' : 'light';
    _nativeTest('$name ($mode)', (tester) async {
      await tester.runAsync(loadGoldenFonts);
      usePhoneSurface(tester);
      await tester.pumpWidget(goldenApp(home: home(), brightness: brightness, overrides: overrides()));
      await _settle(tester);
      await before(tester);
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/${name}_$mode.png'));
    });
  }
}

Future<void> _nativeFonts() async {
  await loadEmojiFont();
  // Linux has no Apple system faces. Use the same licensed CJK test fonts
  // under Flutter's iOS aliases, never change the production font selection.
  final dir = Platform.environment['DSH_TEST_FONT_DIR'] ?? '/usr/share/fonts/noto-cjk';
  for (final family in ['CupertinoSystemText', 'CupertinoSystemDisplay', '.AppleSystemUIFont']) {
    final loader = FontLoader(family);
    for (final face in ['Light', 'Regular', 'Bold']) {
      loader.addFont(Future.value(ByteData.sublistView(File('$dir/NotoSansCJK-$face.ttc').readAsBytesSync())));
    }
    await loader.load();
  }
}

void main() {
  setUpAll(_nativeFonts);

  _nativeGolden('native_sidebar_all', _shell, overrides: _data, before: _before);
  _nativeGolden('native_sidebar_workspace', _shell, overrides: () => _data(scoped: true), before: _before);
  _nativeGolden(
    'native_sidebar_scope',
    _shell,
    overrides: _data,
    before: (tester) async {
      await _before(tester);
      showWorkspaceSheet(tester.element(find.byType(HomeShell)), onManage: () {});
      await _settle(tester);
    },
  );
  _nativeGolden(
    'native_sidebar_options',
    _shell,
    overrides: _data,
    before: (tester) async {
      await _before(tester);
      showDrawerViewSheet(tester.element(find.byType(HomeShell)));
      await _settle(tester);
    },
  );

  for (final layout in DrawerLayout.values) {
    _nativeTest('iOS ignores saved ${layout.name} but preserves categories and preferences', (tester) async {
      final c = await _pump(tester, view: _legacy.copyWith(layout: layout));
      expect(find.text('对话分类'), findsOneWidget);
      expect(find.text('运维'), findsOneWidget);
      expect(find.text('按工作区'), findsNothing);
      expect(find.text('按工作区树'), findsNothing);
      expect(c.read(drawerPresentationLayoutProvider), DrawerLayout.time);
      expect(c.read(effectiveDrawerSortProvider), DrawerSort.activity);
      final view = c.read(drawerViewProvider);
      expect(view.layout, layout);
      expect(view.sort, DrawerSort.manual);
      expect(view.manualOrder, _legacy.manualOrder);
      expect(view.collapsedWorkspaces, _legacy.collapsedWorkspaces);
      expect(view.byId('f1')!.sessionIds, ['s3', 's4']);
    });
  }

  _nativeTest('workspace scope shows category intersection, without losing its other workspace member', (tester) async {
    final c = await _pump(tester, scoped: true);
    expect(find.text('工作区：客户端'), findsOneWidget);
    expect(find.text('此工作区内的对话分类'), findsOneWidget);
    final category = tester.widget<DrawerFolderHeader>(find.byType(DrawerFolderHeader));
    expect(category.count, 1);
    expect(c.read(drawerViewProvider).byId('f1')!.sessionIds, ['s3', 's4']);
    expect(find.widgetWithText(SessionTile, '解释 proot 的 link2symlink'), findsNothing);
    expect(find.widgetWithText(SessionTile, '重构 sessions_state 的刷新逻辑'), findsOneWidget);
    expect(c.read(effectiveDrawerSortProvider), DrawerSort.manual);
    showDrawerViewSheet(tester.element(find.byType(HomeShell)));
    await _settle(tester);
    expect(find.text('手动排序'), findsOneWidget);
    expect(find.text('添加工作区'), findsNothing);
    expect(find.textContaining('手动排序只调整'), findsOneWidget);
    await tester.runAsync(() => c.read(drawerViewProvider.notifier).setSort(DrawerSort.activity));
    await _settle(tester);
    expect(find.textContaining('手动排序只调整'), findsNothing);
  });

  _nativeTest('an entirely classified workspace does not show a false empty-workspace message', (tester) async {
    final view = _legacy.copyWith(
      folders: [
        _legacy.folders.first.copyWith(sessionIds: ['s1', 's2', 's4', 's6']),
        _legacy.folders.last,
      ],
    );
    final c = await _pump(tester, scoped: true, view: view);
    expect(find.text('这个工作区还没有对话'), findsNothing);
    expect(find.byKey(const ValueKey('native-unclassified-label')), findsNothing);
    expect(tester.widget<DrawerFolderHeader>(find.byType(DrawerFolderHeader)).count, 4);
    expect(c.read(drawerScopeProvider)!.sessions, hasLength(4));
    for (final title in ['修复登录按钮重复提交', '给设置页加深色模式', '重构 sessions_state 的刷新逻辑', 'DeepSeek API 计费怎么算']) {
      expect(find.widgetWithText(SessionTile, title), findsOneWidget);
    }
  });

  _nativeTest('scope selection is explicit and the native list does not reintroduce a layout switch', (tester) async {
    final c = await _pump(tester);
    await tester.tap(find.text('全部对话'));
    await _settle(tester);
    expect(find.text('浏览范围'), findsOneWidget);
    expect(find.textContaining('新对话'), findsWidgets);
    expect(find.text('添加工作区'), findsOneWidget);
    await tester.tap(find.text('客户端'));
    await _settle(tester);
    expect(c.read(workspacePrefsProvider).selected, 'ws-2');
    expect(c.read(selectedWorkspaceProvider)?.path, '/root/projects/app');
    expect(find.text('工作区：客户端'), findsOneWidget);
    expect(find.byType(DrawerLayoutSwitch), findsNothing);
  });

  _nativeTest('iPad workspace shortcuts always select; all does not rewrite old folds', (tester) async {
    final view = _legacy.copyWith(folders: [_legacy.folders.first, _legacy.folders.last.copyWith(collapsed: false)]);
    final c = await _pump(tester, width: 1280, view: view);
    await tester.tap(find.byKey(const ValueKey('outline-ws-ws-2')));
    await _settle(tester);
    expect(c.read(workspacePrefsProvider).selected, 'ws-2');
    expect(c.read(drawerViewProvider).collapsedWorkspaces, _legacy.collapsedWorkspaces);
    expect(find.byKey(const ValueKey('outline-folder-f2')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('outline-folder-f1')));
    await _settle(tester);
    expect(c.read(workspacePrefsProvider).selected, 'ws-2', reason: 'category reveal must not change the creation cwd');
    expect(c.read(drawerViewProvider).byId('f2')!.collapsed, isFalse, reason: 'an out-of-scope category is not folded');
    await tester.tap(find.byKey(const ValueKey('outline-all')));
    await _settle(tester);
    expect(c.read(workspacePrefsProvider).selected, isNull);
    expect(c.read(drawerViewProvider).collapsedWorkspaces, _legacy.collapsedWorkspaces);
  });

  _nativeTest('English scope and category actions remain reachable at 320dp and 200 percent text', (tester) async {
    useEnglish();
    await _pump(tester, width: 320, textScale: 2);
    showWorkspaceSheet(tester.element(find.byType(HomeShell)), onManage: () {});
    await _settle(tester);
    expect(find.text('Browse chats'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/native_sidebar_scope_english_large.png'));
    await tester.ensureVisible(find.text('Manage workspaces'));
    expect(find.text('Manage workspaces'), findsOneWidget);
  });

  _nativeTest('320dp and 200 percent text retain the scope and category actions without overflow', (tester) async {
    await _pump(tester, width: 320, textScale: 2);
    expect(tester.takeException(), isNull);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/native_sidebar_large_light.png'));
    showDrawerViewSheet(tester.element(find.byType(HomeShell)));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('新建分类'));
    expect(find.text('新建分类'), findsOneWidget);
    expect(find.text('手动排序'), findsNothing);
  });
}
