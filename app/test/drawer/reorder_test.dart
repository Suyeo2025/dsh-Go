// Dragging rows in the workspace groups (手动排序 only): where a drop may land
// (its own group only; the pinned zone follows its neighbours), the order
// kept on this phone (never `workspace/insertSessionBefore`: DSH Web keeps
// its own and reads no Host order), the pin on the Host across the pinned
// zone, and putting the pin back.
//
//   flutter test test/drawer/reorder_test.dart

import 'package:dsh_app/state/drawer_view_state.dart';
import 'package:dsh_app/state/workspaces_state.dart';
import 'package:dsh_app/ui/shell/drawer/drawer_list.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sm_ui_support.dart';

const _tree = DrawerView(loaded: true, layout: DrawerLayout.tree);

/// 手动排序, w1 kept as c, a, b.
const _manual = DrawerView(
  loaded: true,
  layout: DrawerLayout.tree,
  sort: DrawerSort.manual,
  manualOrder: {
    'w1': ['c', 'a', 'b'],
  },
);

TreeSlot _head(String g) => TreeSlot(groupId: g, header: true);
TreeSlot _row(String g, String id, {bool pinned = false}) => TreeSlot(groupId: g, sessionId: id, pinned: pinned);

RecordingWorkspaces _registry({List<String> pinned = const []}) => RecordingWorkspaces(
  WorkspacesState(
    status: WorkspacesStatus.ready,
    workspaces: [
      smWorkspace('w1', ['c', 'a', 'b']),
      smWorkspace('w2', ['d']),
    ],
    pinnedSessionIds: pinned,
  ),
);

final _sessions = [
  smSession('a'),
  smSession('b', age: const Duration(minutes: 1)),
  smSession('c', age: const Duration(minutes: 2)),
  smSession('d', age: const Duration(minutes: 3)),
];

/// Long press on [id]'s row, then move it by [dy] in small steps and let go.
Future<void> _drag(WidgetTester tester, String id, double dy) async {
  final gesture = await tester.startGesture(tester.getCenter(smTitle(id)), kind: PointerDeviceKind.touch);
  await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
  final steps = (dy.abs() / 8).ceil();
  for (var i = 0; i < steps; i++) {
    await gesture.moveBy(Offset(0, dy / steps));
    await tester.pump(const Duration(milliseconds: 16));
  }
  await tester.pump(const Duration(milliseconds: 200));
  await gesture.up();
  await settleActions(tester);
}

/// w1's rows top to bottom.
List<String> _order(WidgetTester tester) {
  final ids = ['a', 'b', 'c'];
  ids.sort((x, y) => tester.getTopLeft(smTitle(x)).dy.compareTo(tester.getTopLeft(smTitle(y)).dy));
  return ids;
}

void main() {
  group('treeDropOf', () {
    test('within its group: the next row of its zone is the anchor, none at the end', () {
      final order = [const TreeSlot(), _head('w1'), _row('w1', 'c'), _row('w1', 'b'), _row('w1', 'a'), _head('w2')];
      expect(treeDropOf(order, 4), const TreeDrop(workspaceId: 'w1', sessionId: 'a'));
      final up = [const TreeSlot(), _head('w1'), _row('w1', 'a'), _row('w1', 'c'), _row('w1', 'b')];
      expect(treeDropOf(up, 2), const TreeDrop(workspaceId: 'w1', sessionId: 'a', beforeId: 'c'));
    });

    test('another group, above every group or first in the list: no drop', () {
      final other = [_head('w1'), _row('w1', 'c'), _row('w2', 'd'), _row('w1', 'a'), _head('w2')];
      expect(treeDropOf(other, 2), isNull);
      final top = [_row('w1', 'a'), _head('w1'), _row('w1', 'c')];
      expect(treeDropOf(top, 0), isNull);
      final above = [const TreeSlot(), _row('w1', 'a'), _head('w1'), _row('w1', 'c')];
      expect(treeDropOf(above, 1), isNull);
    });

    test('into the pinned zone pins it, out of it unpins it; the anchor stays in its zone', () {
      final intoPinned = [_head('w1'), _row('w1', 'a'), _row('w1', 'b', pinned: true), _row('w1', 'c')];
      expect(treeDropOf(intoPinned, 1), const TreeDrop(workspaceId: 'w1', sessionId: 'a', beforeId: 'b', pin: true));
      final outOfPinned = [_head('w1'), _row('w1', 'c'), _row('w1', 'b', pinned: true), _row('w1', 'a')];
      expect(treeDropOf(outOfPinned, 2), const TreeDrop(workspaceId: 'w1', sessionId: 'b', beforeId: 'a', pin: false));
      // On the boundary it keeps its zone: a pinned row after the last pinned one.
      final boundary = [_head('w1'), _row('w1', 'x', pinned: true), _row('w1', 'b', pinned: true), _row('w1', 'c')];
      expect(treeDropOf(boundary, 2), const TreeDrop(workspaceId: 'w1', sessionId: 'b'));
    });
  });

  testWidgets('手动排序: a long press lifts a row; the order is kept on this phone, nothing sent', (tester) async {
    final registry = _registry();
    final container = await pumpSmList(tester, sessions: _sessions, workspaces: registry, view: _manual);
    expect(_order(tester), ['c', 'a', 'b']);
    // c, a, b: a goes below b (to the end).
    await _drag(tester, 'a', 60);
    expect(container.read(drawerViewProvider).manualOrder['w1'], ['c', 'b', 'a']);
    expect(_order(tester), ['c', 'b', 'a']);
    // c, b, a: a goes back to the top, before c.
    await _drag(tester, 'a', -100);
    expect(container.read(drawerViewProvider).manualOrder['w1'], ['a', 'c', 'b']);
    // DSH Web reads no Host order: workspace/insertSessionBefore is never sent.
    expect(registry.moves, isEmpty);
  });

  testWidgets('最近更新: no drag; a long press is the actions, the rows newest first', (tester) async {
    final registry = _registry();
    final pressed = <String>[];
    await pumpSmList(
      tester,
      sessions: _sessions,
      workspaces: registry,
      view: _tree,
      onLongPress: (s) => pressed.add(s.sessionId),
    );
    expect(_order(tester), ['a', 'b', 'c']);
    await _drag(tester, 'a', 60);
    expect(_order(tester), ['a', 'b', 'c']);
    expect(pressed, ['a']);
    expect(registry.moves, isEmpty);
  });

  testWidgets('dropped in another workspace: nothing changes, it springs back', (tester) async {
    final registry = _registry();
    final container = await pumpSmList(tester, sessions: _sessions, workspaces: registry, view: _manual);
    await _drag(tester, 'a', 140);
    expect(container.read(drawerViewProvider).manualOrder['w1'], ['c', 'a', 'b']);
    expect(registry.pins, isEmpty);
  });

  testWidgets('dragged above the pinned row: pinned on the Host, the order kept here', (tester) async {
    final registry = _registry(pinned: ['c']);
    final container = await pumpSmList(tester, sessions: _sessions, workspaces: registry, view: _manual);
    // Pinned zone: c; then a, b. Drag b over c.
    await _drag(tester, 'b', -100);
    expect(registry.pins, [('b', true)]);
    expect(registry.moves, isEmpty);
    expect(container.read(drawerViewProvider).manualOrder['w1']!.indexOf('b'), 0);
    await tester.pump(const Duration(seconds: 6));
    expect(registry.state.pinnedSessionIds, contains('b'));
  });

  testWidgets('revertDropPin: the pin back as it was; when that fails too, 置顶状态没有恢复', (tester) async {
    final registry = _registry(pinned: ['c', 'b']);
    final container = await pumpSmList(tester, sessions: _sessions, workspaces: registry, view: _manual);
    await revertDropPin(container.read, 'b', pinned: true);
    expect(registry.pins, [('b', false)]);
    // Already back: nothing to undo.
    await revertDropPin(container.read, 'b', pinned: true);
    expect(registry.pins, [('b', false)]);
    registry.pinFails = true;
    final messenger = tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger).last);
    await revertDropPin(container.read, 'c', pinned: true, messenger: messenger);
    await tester.pump();
    expect(find.text('置顶状态没有恢复'), findsOneWidget);
  });

  testWidgets('a read-only list cannot drag: a long press does nothing to the order', (tester) async {
    final registry = RecordingWorkspaces(const WorkspacesState(status: WorkspacesStatus.loading, workspaces: []));
    final container = await pumpSmList(tester, sessions: _sessions, workspaces: registry, view: _manual);
    await _drag(tester, 'a', 60);
    expect(registry.moves, isEmpty);
    expect(container.read(drawerViewProvider).manualOrder['w1'], ['c', 'a', 'b']);
  });
}
