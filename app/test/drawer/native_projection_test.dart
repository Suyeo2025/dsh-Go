// iOS projects one navigation model without migrating the saved Android/Web-era
// layout or changing shared folder membership. All inputs are local fixtures;
// touching the production connection provider fails instead of opening a host.
import 'dart:convert';

import 'package:dsh_app/platform/platform_caps.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/drawer_view_state.dart';
import 'package:dsh_app/state/session_attention_state.dart';
import 'package:dsh_app/state/session_created_state.dart';
import 'package:dsh_app/state/session_folder_sync.dart';
import 'package:dsh_app/state/workspaces_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _now = DateTime(2026, 11, 8, 12);
const _pins = ['a-pin', 'b-pin', 'a-filed'];
const _folders = [
  DrawerFolder(
    id: 'cross-workspace',
    name: 'whole运维',
    tint: 3,
    emoji: '🧰',
    collapsed: true,
    sessionIds: ['a-filed', 'b-filed', 'archived-or-unlisted'],
  ),
  DrawerFolder(id: 'only-beta', name: '另一分类', sessionIds: ['b-only']),
  DrawerFolder(id: 'empty', name: '空分类'),
];
const _pending = {'a-old': PendingKind.question, 'b-only': PendingKind.approval};
const _unread = {'a-filed', 'b-pin'};
final _created = <String, DateTime>{
  'a-new': _now.subtract(const Duration(days: 20)),
  'a-old': _now.subtract(const Duration(minutes: 1)),
};

SessionSummary _session(String id, int age, {bool running = false}) => SessionSummary(
  sessionId: id,
  updatedAt: _now.subtract(Duration(minutes: age)),
  running: running,
  blank: false,
  agentAvailable: running,
  cwd: id.startsWith('a-') ? '/srv/work' : '/srv/work/tools',
  projections: SessionProjections(1, {'title': id}),
);

final _sessions = [
  _session('a-new', 1, running: true),
  _session('a-filed', 2),
  _session('a-pin', 3),
  _session('b-filed', 4, running: true),
  _session('b-pin', 5),
  _session('b-only', 6),
  _session('a-old', 7),
  _session('loose', 8),
];
final _workspaces = [
  Workspace(
    workspaceId: 'alpha',
    path: '/srv/work',
    title: 'Alpha',
    sessionIds: ['a-new', 'a-old', 'a-filed', 'a-pin', 'archived-or-unlisted'],
  ),
  Workspace(workspaceId: 'beta', path: '/srv/work/tools', title: 'Beta', sessionIds: ['b-filed', 'b-only', 'b-pin']),
  Workspace(workspaceId: 'empty-workspace', path: '/other', title: 'Empty', sessionIds: const []),
];

DrawerView _view(DrawerLayout layout, {DrawerSort sort = DrawerSort.manual}) => DrawerView(
  loaded: true,
  layout: layout,
  sort: sort,
  folders: _folders,
  collapsedWorkspaces: const {'alpha', 'beta'},
  manualOrder: const {
    'alpha': ['a-old', 'a-new', 'a-pin', 'a-filed'],
    'beta': ['b-only', 'b-filed', 'b-pin'],
  },
  folderSyncMode: FolderSyncMode.shared,
);

class _View extends DrawerViewController {
  _View(this.initial);
  final DrawerView initial;
  @override
  DrawerView build() => initial;
}

class _Filter extends DrawerFilterController {
  _Filter(this.initial);
  final DrawerFilter initial;
  @override
  DrawerFilter build() => initial;
}

class _Selection extends Notifier<String?> {
  @override
  String? build() => null;
  void select(String? value) => state = value;
}

final _selection = NotifierProvider<_Selection, String?>(_Selection.new);

class _Registry extends WorkspacesController {
  _Registry(this.ready);
  final bool ready;
  @override
  WorkspacesState build() => WorkspacesState(
    status: ready ? WorkspacesStatus.ready : WorkspacesStatus.loading,
    workspaces: _workspaces,
    pinnedSessionIds: _pins,
  );
}

class _Pending extends PendingInteractionsController {
  @override
  Map<String, PendingKind> build() => _pending;
}

class _Created extends SessionCreatedController {
  @override
  Map<String, DateTime> build() => _created;
}

List<Override> _overrides(DrawerView saved, {String? selected, DrawerFilter filter = DrawerFilter.all}) => [
  drawerViewProvider.overrideWith(() => _View(saved)),
  drawerFilterProvider.overrideWith(() => _Filter(filter)),
  selectedWorkspaceIdProvider.overrideWithValue(selected),
  activeConnectionProvider.overrideWith((ref) => throw StateError('A presentation must not connect to a real host.')),
];

ProviderContainer _container(DrawerView saved, {String? selected, DrawerFilter filter = DrawerFilter.all}) =>
    ProviderContainer(
      overrides: _overrides(saved, selected: selected, filter: filter),
    );

List<SessionSummary> _scope(String? selected) {
  if (selected == null) return List.of(_sessions);
  final members = _workspaces.firstWhere((workspace) => workspace.workspaceId == selected).sessionIds.toSet();
  return _sessions.where((session) => members.contains(session.sessionId)).toList();
}

List<DrawerBlock> _project(DrawerView saved, {String? selected, DrawerFilter filter = DrawerFilter.all}) {
  final container = _container(saved, selected: selected, filter: filter);
  try {
    final view = saved.copyWith(sort: container.read(effectiveDrawerSortProvider));
    final layout = container.read(drawerPresentationLayoutProvider);
    final sessions = _scope(selected);
    if (layout == DrawerLayout.time) {
      return drawerBlocks(
        sessions: sessions,
        pinnedIds: _pins,
        view: view,
        filter: filter,
        pending: _pending,
        unread: _unread,
        createdAt: _created,
        now: _now,
        scoped: selected != null,
      );
    }
    return drawerTreeBlocks(
      sessions: sessions,
      workspaces: _workspaces,
      pinnedIds: _pins,
      view: view,
      filter: filter,
      pending: _pending,
      unread: _unread,
      createdAt: _created,
      now: _now,
      scoped: selected != null,
      selectedWorkspaceId: selected,
      nested: layout == DrawerLayout.nested,
    );
  } finally {
    container.dispose();
  }
}

List<String> _ids(DrawerBlock block) => block.items.map((session) => session.sessionId).toList();
Iterable<String> _allIds(Iterable<DrawerBlock> blocks) sync* {
  for (final block in blocks) {
    yield* _ids(block);
    if (block is WorkspaceBlock) yield* _allIds(block.children);
  }
}

List<Object?> _shape(Iterable<DrawerBlock> blocks) => [
  for (final block in blocks)
    switch (block) {
      PinnedBlock() => ['pinned', _ids(block)],
      FolderBlock(:final folder) => ['folder', folder.id, folder.collapsed, _ids(block)],
      DayBlock(:final day) => ['day', day.name, _ids(block)],
      FilteredBlock(:final filter) => ['filter', filter.name, _ids(block)],
      WorkspaceBlock(:final workspace, :final collapsed, :final children, :final depth) => [
        'workspace',
        workspace.workspaceId,
        collapsed,
        depth,
        _ids(block),
        _shape(children),
      ],
      LooseBlock() => ['loose', _ids(block)],
      _ => throw StateError('Unexpected projection block'),
    },
];

void _expectExactlyScope(List<DrawerBlock> blocks, String? selected) {
  final actual = _allIds(blocks).toList();
  final expected = _scope(selected).map((session) => session.sessionId).toList();
  expect(actual, unorderedEquals(expected));
  expect(actual.toSet(), hasLength(actual.length), reason: 'A conversation must occur in exactly one section.');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TargetPlatform? previousPlatform;
  bool? previousRemoteOnly;
  setUp(() {
    previousPlatform = debugDefaultTargetPlatformOverride;
    previousRemoteOnly = debugRemoteOnlyOverride;
    debugRemoteOnlyOverride = null;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = previousPlatform;
    debugRemoteOnlyOverride = previousRemoteOnly;
  });

  test('pure layout resolver ignores every legacy layout on native and preserves all Android layouts', () {
    for (final saved in DrawerLayout.values) {
      expect(resolveDrawerPresentation(saved: saved, native: true, manualWorkspace: false), DrawerLayout.time);
      expect(resolveDrawerPresentation(saved: saved, native: true, manualWorkspace: true), DrawerLayout.tree);
      for (final manual in [false, true]) {
        expect(resolveDrawerPresentation(saved: saved, native: false, manualWorkspace: manual), saved);
      }
    }
  });

  test('iOS provider matrix allows manual sorting only for an explicit workspace and filter all', () {
    for (final layout in DrawerLayout.values) {
      for (final sort in DrawerSort.values) {
        for (final selected in <String?>[null, 'alpha']) {
          for (final filter in DrawerFilter.values) {
            final saved = _view(layout, sort: sort);
            final container = _container(saved, selected: selected, filter: filter);
            try {
              final canManual = selected != null && filter == DrawerFilter.all;
              final effective = sort == DrawerSort.manual && !canManual ? DrawerSort.activity : sort;
              expect(
                container.read(canManuallySortDrawerProvider),
                canManual,
                reason: '$layout / $sort / $selected / $filter',
              );
              expect(container.read(effectiveDrawerSortProvider), effective);
              expect(
                container.read(drawerPresentationLayoutProvider),
                sort == DrawerSort.manual && canManual ? DrawerLayout.tree : DrawerLayout.time,
              );
              expect(container.read(drawerViewProvider), same(saved));
              expect(
                container.read(drawerViewProvider).sort,
                sort,
                reason: 'Effective fallback must not rewrite the saved sort.',
              );
              expect(container.read(drawerViewProvider).layout, layout);
            } finally {
              container.dispose();
            }
          }
        }
      }
    }
  });

  test('selection and filter transitions restore manual presentation without erasing saved ordering', () {
    final saved = _view(DrawerLayout.nested);
    final before = jsonEncode(saved.toJson());
    final container = ProviderContainer(
      overrides: [
        drawerViewProvider.overrideWith(() => _View(saved)),
        drawerFilterProvider.overrideWith(() => _Filter(DrawerFilter.all)),
        selectedWorkspaceIdProvider.overrideWith((ref) => ref.watch(_selection)),
        activeConnectionProvider.overrideWith((ref) => throw StateError('No host transport is needed.')),
      ],
    );
    addTearDown(container.dispose);
    void expectProjection(bool manual) {
      expect(container.read(canManuallySortDrawerProvider), manual);
      expect(container.read(effectiveDrawerSortProvider), manual ? DrawerSort.manual : DrawerSort.activity);
      expect(container.read(drawerPresentationLayoutProvider), manual ? DrawerLayout.tree : DrawerLayout.time);
      expect(jsonEncode(container.read(drawerViewProvider).toJson()), before);
    }

    expectProjection(false);
    container.read(_selection.notifier).select('alpha');
    expectProjection(true);
    for (final filter in DrawerFilter.values.where((filter) => filter != DrawerFilter.all)) {
      container.read(drawerFilterProvider.notifier).set(filter);
      expectProjection(false);
    }
    container.read(drawerFilterProvider.notifier).set(DrawerFilter.all);
    expectProjection(true);
    container.read(_selection.notifier).select(null);
    expectProjection(false);
    container.read(_selection.notifier).select('beta');
    expectProjection(true);
  });

  test(
    'native projection leaves raw legacy prefs, folds, manual orders and global shared memberships untouched',
    () async {
      for (final layout in DrawerLayout.values) {
        final saved = _view(layout);
        final document = {
          ...saved.toJson(),
          'folderCollapsed': {'cross-workspace': true},
          'futurePreference': {'mustRemain': true},
        };
        final raw = '  ${jsonEncode(document)} \n';
        const key = 'drawer.view.native-projection-fixture';
        SharedPreferences.setMockInitialValues({key: raw});
        final prefs = await SharedPreferences.getInstance();
        final before = jsonEncode(saved.toJson());
        for (final selected in <String?>[null, 'alpha', 'beta', 'empty-workspace']) {
          for (final filter in DrawerFilter.values) {
            _project(saved, selected: selected, filter: filter);
          }
        }
        expect(prefs.getKeys(), {key});
        expect(
          prefs.getString(key),
          raw,
          reason: 'Presentation reads must not persist a new layout or normalize unknown prefs.',
        );
        expect(jsonEncode(saved.toJson()), before);
        expect(saved.layout, layout);
        expect(saved.sort, DrawerSort.manual);
        expect(saved.manualOrder['alpha'], ['a-old', 'a-new', 'a-pin', 'a-filed']);
        expect(saved.collapsedWorkspaces, {'alpha', 'beta'});
        expect(saved.folders.first.collapsed, isTrue);
        expect(saved.folderSyncMode, FolderSyncMode.shared);
        expect(saved.folders.first.sessionIds, ['a-filed', 'b-filed', 'archived-or-unlisted']);
      }
    },
  );

  test('all-conversation native structure is identical for time/tree/nested and covers each scoped row once', () {
    final shapes = [for (final layout in DrawerLayout.values) _shape(_project(_view(layout)))];
    expect(shapes[1], shapes[0]);
    expect(shapes[2], shapes[0]);
    for (final layout in DrawerLayout.values) {
      final blocks = _project(_view(layout));
      _expectExactlyScope(blocks, null);
      expect(blocks.first, isA<PinnedBlock>());
      expect(_ids(blocks.first), ['a-pin', 'b-pin']);
      expect(blocks.whereType<WorkspaceBlock>(), isEmpty);
      expect(blocks.whereType<FolderBlock>().map((block) => block.folder.id), [
        'cross-workspace',
        'only-beta',
        'empty',
      ]);
      expect(_ids(blocks.whereType<FolderBlock>().first), ['a-filed', 'b-filed']);
      expect(blocks.whereType<DayBlock>(), isNotEmpty);
      expect(_allIds(blocks), isNot(contains('archived-or-unlisted')));
    }
  });

  test('selected workspace shows the intersection of cross-workspace categories without changing the category', () {
    for (final layout in DrawerLayout.values) {
      for (final selected in ['alpha', 'beta']) {
        final saved = _view(layout, sort: DrawerSort.activity);
        final blocks = _project(saved, selected: selected);
        _expectExactlyScope(blocks, selected);
        final cross = blocks.whereType<FolderBlock>().first;
        expect(cross.folder, same(saved.folders.first));
        expect(cross.folder.sessionIds, ['a-filed', 'b-filed', 'archived-or-unlisted']);
        expect(_ids(cross), [selected == 'alpha' ? 'a-filed' : 'b-filed']);
        expect(blocks.whereType<FolderBlock>().any((block) => block.folder.id == 'empty'), isFalse);
        expect(
          blocks.whereType<FolderBlock>().map((block) => block.folder.id),
          selected == 'alpha' ? ['cross-workspace'] : ['cross-workspace', 'only-beta'],
        );
        expect(_allIds(blocks), isNot(contains(selected == 'alpha' ? 'b-filed' : 'a-filed')));
      }
      expect(_project(_view(layout, sort: DrawerSort.activity), selected: 'empty-workspace'), isEmpty);
    }
  });

  test('manual workspace order is usable but saved workspace folds cannot hide the selected native scope', () {
    for (final layout in DrawerLayout.values) {
      final blocks = _project(_view(layout), selected: 'alpha');
      _expectExactlyScope(blocks, 'alpha');
      final group = blocks.whereType<WorkspaceBlock>().single;
      expect(group.workspace.workspaceId, 'alpha');
      expect(group.collapsed, isFalse);
      expect(group.canReorder, isTrue);
      expect(group.children, isEmpty);
      expect(_ids(group), ['a-pin', 'a-old', 'a-new']);
      expect(_ids(blocks.whereType<FolderBlock>().single), ['a-filed']);
      expect(drawerSelectableIds(blocks), [
        'a-pin',
        'a-old',
        'a-new',
      ], reason: 'The local category fold remains local and still hides its member from select-all.');
    }
  });

  test('nonmanual native sorting remains chronological in either scope', () {
    for (final layout in DrawerLayout.values) {
      final activity = _project(_view(layout, sort: DrawerSort.activity), selected: 'alpha');
      final created = _project(_view(layout, sort: DrawerSort.created), selected: 'alpha');
      expect(activity.whereType<WorkspaceBlock>(), isEmpty);
      expect(created.whereType<WorkspaceBlock>(), isEmpty);
      expect(activity.whereType<DayBlock>().expand(_ids), ['a-new', 'a-old']);
      expect(created.whereType<DayBlock>().expand(_ids), ['a-old', 'a-new']);
    }
  });

  test('native status filters are flat and scoped regardless of legacy layout or manual preference', () {
    for (final selected in <String?>[null, 'alpha', 'beta']) {
      for (final filter in DrawerFilter.values.where((filter) => filter != DrawerFilter.all)) {
        final expected = _scope(selected)
            .where((session) => drawerFilterMatches(filter, session, _pending, _unread))
            .map((session) => session.sessionId)
            .toList();
        final shapes = <List<Object?>>[];
        for (final layout in DrawerLayout.values) {
          final blocks = _project(_view(layout), selected: selected, filter: filter);
          expect(blocks, hasLength(1));
          expect(blocks.single, isA<FilteredBlock>());
          expect(_ids(blocks.single), expected);
          expect(_allIds(blocks).toSet(), hasLength(expected.length));
          shapes.add(_shape(blocks));
        }
        expect(shapes[1], shapes[0]);
        expect(shapes[2], shapes[0]);
      }
    }
  });

  test('Android provider and projection retain all three saved display modes and manual preferences', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    for (final layout in DrawerLayout.values) {
      for (final filter in DrawerFilter.values) {
        final saved = _view(layout);
        final container = _container(saved, filter: filter);
        try {
          expect(container.read(drawerPresentationLayoutProvider), layout);
          expect(container.read(effectiveDrawerSortProvider), DrawerSort.manual);
          expect(container.read(canManuallySortDrawerProvider), isTrue);
          expect(container.read(drawerViewProvider), same(saved));
        } finally {
          container.dispose();
        }
      }
      final blocks = _project(_view(layout));
      _expectExactlyScope(blocks, null);
      final groups = drawerWorkspaceGroups(blocks).toList();
      switch (layout) {
        case DrawerLayout.time:
          expect(groups, isEmpty);
          expect(blocks.whereType<DayBlock>(), isNotEmpty);
        case DrawerLayout.tree:
          expect(blocks.whereType<WorkspaceBlock>(), hasLength(3));
          expect(groups.every((group) => group.children.isEmpty), isTrue);
          expect(groups.first.collapsed, isTrue);
        case DrawerLayout.nested:
          expect(blocks.whereType<WorkspaceBlock>(), hasLength(2));
          expect(groups.first.workspace.workspaceId, 'alpha');
          expect(groups.first.children.single.workspace.workspaceId, 'beta');
          expect(groups.first.children.single.depth, 1);
          expect(groups.first.collapsed, isTrue);
      }
    }
  });

  testWidgets('watchDrawerBlocks dispatches the effective native model, not the stored layout', (tester) async {
    try {
      for (final layout in DrawerLayout.values) {
        for (final selected in <String?>[null, 'alpha']) {
          List<DrawerBlock>? actual;
          await tester.pumpWidget(
            ProviderScope(
              key: ValueKey('$layout/$selected'),
              overrides: [
                ..._overrides(_view(layout), selected: selected),
                drawerScopeProvider.overrideWithValue(
                  DrawerScope(sessions: _scope(selected), bots: const [], scoped: selected != null),
                ),
                workspacesProvider.overrideWith(() => _Registry(true)),
                workspaceSectionsProvider.overrideWithValue([
                  WorkspaceSection(WorkspaceSectionKind.rest, null, _workspaces),
                ]),
                pendingInteractionsProvider.overrideWith(_Pending.new),
                unreadSessionIdsProvider.overrideWithValue(_unread),
                sessionCreatedProvider.overrideWith(_Created.new),
              ],
              child: Consumer(
                builder: (context, ref, _) {
                  actual = watchDrawerBlocks(ref, now: _now);
                  return const SizedBox.shrink();
                },
              ),
            ),
          );
          expect(actual, isNotNull);
          expect(_shape(actual!), _shape(_project(_view(layout), selected: selected)));
          _expectExactlyScope(actual!, selected);
          expect(tester.takeException(), isNull);
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      // Widget binding checks foundation globals before the outer tearDown.
      debugDefaultTargetPlatformOverride = previousPlatform;
    }
  });

  testWidgets('manual native dispatch still disables drag for readonly scope or an unready registry', (tester) async {
    try {
      for (final readonly in [false, true]) {
        for (final ready in [false, true]) {
          List<DrawerBlock>? actual;
          await tester.pumpWidget(
            ProviderScope(
              key: ValueKey('$readonly/$ready'),
              overrides: [
                ..._overrides(_view(DrawerLayout.nested), selected: 'alpha'),
                drawerScopeProvider.overrideWithValue(
                  DrawerScope(sessions: _scope('alpha'), bots: const [], scoped: true, readOnly: readonly),
                ),
                workspacesProvider.overrideWith(() => _Registry(ready)),
                workspaceSectionsProvider.overrideWithValue([
                  WorkspaceSection(WorkspaceSectionKind.rest, null, _workspaces),
                ]),
                pendingInteractionsProvider.overrideWith(_Pending.new),
                unreadSessionIdsProvider.overrideWithValue(_unread),
              ],
              child: Consumer(
                builder: (context, ref, _) {
                  actual = watchDrawerBlocks(ref, now: _now);
                  return const SizedBox.shrink();
                },
              ),
            ),
          );
          final group = actual!.whereType<WorkspaceBlock>().single;
          expect(group.canReorder, !readonly && ready);
          expect(group.collapsed, isFalse);
          _expectExactlyScope(actual!, 'alpha');
          expect(tester.takeException(), isNull);
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      // Widget binding checks foundation globals before the outer tearDown.
      debugDefaultTargetPlatformOverride = previousPlatform;
    }
  });
}
