// What the drawer's folder and multi-select controls do:
// the flows behind the sheets, bulk 归档 / 置顶 / 移到文件夹, and the undo
// toasts. Archiving follows the single-row archive in sessions_drawer.dart
// (hide at once; stop running work and archive when the undo window ends).
// Permanent session deletion lives in session_deletion.dart and has no undo;
// deleting a folder here keeps its conversations and can be undone.

import 'dart:async';

import 'package:dsh_client/dsh_client.dart' show SessionSummary;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../feel/feel.dart';
import '../../../l10n/l10n.dart';
import '../../../platform/platform_caps.dart';
import '../../../state/drawer_view_state.dart';
import '../../../state/connection_state.dart';
import '../../../state/hosts_state.dart';
import '../../../state/read_list_identity.dart';
import '../../../state/sessions_state.dart';
import '../../../state/session_folder_sync.dart';
import '../../../state/workspaces_state.dart';
import '../../workspace/workspace_actions.dart' show addWorkspace;
import 'folder_sheets.dart';
import '../session_search_page.dart' show showSessionSearch;
import 'archive_notice.dart';
import 'row_actions.dart';
import '../../common/brief_notice.dart';

void _toast(ScaffoldMessengerState? messenger, String text, {String? undoLabel, VoidCallback? onUndo}) {
  if (messenger == null) return;
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      content: Text(text),
      persist: false,
      action: onUndo == null ? null : SnackBarAction(label: undoLabel ?? appL10n.shellUndo, onPressed: onUndo),
    ),
  );
}

/// 「对话列表」: the sheet, then what was picked in it.
Future<void> openDrawerViewOptions(BuildContext context, WidgetRef ref, {VoidCallback? onClose}) async {
  final action = await showDrawerViewSheet(context);
  if (!context.mounted || action == null) return;
  switch (action) {
    case DrawerViewAction.archived:
      final sessionId = await showSessionSearch(context, archivedOnly: true);
      if (sessionId == null || !context.mounted) return;
      ref.read(currentSessionProvider.notifier).select(sessionId);
      onClose?.call();
    case DrawerViewAction.newFolder:
      await createFolderFlow(context, ref);
    case DrawerViewAction.addWorkspace:
      await addWorkspace(context);
    case DrawerViewAction.manageFolders:
      await showManageFolders(context, onEdit: (folder) => editFolderFlow(context, ref, folder));
    case DrawerViewAction.select:
      ref.read(drawerSelectionProvider.notifier).start();
  }
}

// The lease spans editor/sheet waits and Undo. Returning to a host cannot
// revive a gesture retired by a different owner/client/generation.
Future<T?> _folderAction<T>(
  BuildContext context,
  WidgetRef ref,
  Future<T?> Function(bool Function() owned) action,
) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final host = container.read(activeHostProvider);
  bool isLocal(FolderSyncMode mode) => mode == FolderSyncMode.local || mode == FolderSyncMode.localUnchecked;
  final local = isLocal(container.read(drawerViewProvider).folderSyncMode);
  final live = local ? null : container.read(readListLiveConnectionProvider);
  final identity = local ? null : container.read(readListIdentityProvider);
  final generation = live?.client.mux.generation;
  final ready = live?.client.mux.lastReadyGenerationNumber;
  var retired = false;
  final hosts = container.listen(activeHostProvider, (_, next) {
    if (next != host) retired = true;
  });
  final modes = container.listen(drawerViewProvider.select((v) => v.folderSyncMode), (_, next) {
    if (local && !isLocal(next)) retired = true;
  });
  final clients = local
      ? null
      : container.listen(readListLiveConnectionProvider, (_, next) {
          if (!identical(next, live)) retired = true;
        });
  final owners = local
      ? null
      : container.listen(readListIdentityProvider, (_, next) {
          if (next != identity) retired = true;
        });
  bool owned() =>
      !retired &&
      !hosts.closed &&
      !modes.closed &&
      !(clients?.closed ?? false) &&
      !(owners?.closed ?? false) &&
      identical(live?.client.mux.generation, generation) &&
      live?.client.mux.lastReadyGenerationNumber == ready;
  try {
    return await action(owned);
  } on FolderSyncFailure catch (error) {
    if (owned() && context.mounted && error.code != 'retired') {
      _toast(ScaffoldMessenger.maybeOf(context), folderSyncErrorText(error.code));
    }
    return null;
  } finally {
    hosts.close();
    modes.close();
    clients?.close();
    owners?.close();
  }
}

Future<void> _folderUndo(BuildContext context, String text, bool Function() owned, Future<void> Function() undo) async {
  if (!context.mounted || !owned()) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  Future<void>? restoring;
  // Upstream's undo notice: replaces anything shown or queued and lasts
  // exactly the window, so a later notice also ends this flow's lease.
  final notice = messenger.showUndoNotice(
    text,
    undoLabel: appL10n.shellUndo,
    window: const Duration(seconds: 4),
    onUndo: () {
      if (owned()) {
        restoring = undo().catchError((Object error) {
          if (owned() && context.mounted) {
            _toast(messenger, folderSyncErrorText(error is FolderSyncFailure ? error.code : null));
          }
        });
      }
    },
  );
  await notice.closed;
  await restoring;
}

/// Creates a classification, without creating a directory or changing cwd.
Future<String?> createFolderFlow(
  BuildContext context,
  WidgetRef ref, {
  List<String> sessionIds = const [],
}) => _folderAction<String>(context, ref, (owned) async {
  final view = ref.read(drawerViewProvider.notifier);
  if (!ref.read(drawerViewProvider).foldersWritable) throw const FolderSyncFailure('offline');
  final draft = await showFolderEditor(context, takenNames: ref.read(drawerViewProvider).folders.map((f) => f.name));
  if (!context.mounted || draft == null || !owned()) return null;
  return view.createFolder(draft.name, tint: draft.tint, emoji: draft.emoji, sessionIds: sessionIds, isCurrent: owned);
});

Future<void> editFolderFlow(BuildContext context, WidgetRef ref, DrawerFolder folder) async {
  await _folderAction<void>(context, ref, (owned) async {
    final view = ref.read(drawerViewProvider.notifier);
    if (!ref.read(drawerViewProvider).foldersWritable) throw const FolderSyncFailure('offline');
    var baseline = folder;
    await showFolderEditor(
      context,
      initial: folder,
      takenNames: ref.read(drawerViewProvider).folders.where((f) => f.id != folder.id).map((f) => f.name),
      onSave: (draft) async {
        if (!owned()) throw const FolderSyncFailure('retired');
        try {
          // Only intentionally edited fields are commands. A rename must not
          // clear a tint hidden behind an emoji, or undo another end's mark.
          if (draft.name == folder.name && draft.tint == folder.tint && draft.emoji == folder.emoji) return;
          await view.updateFolder(
            folder.id,
            name: draft.name == folder.name ? null : draft.name,
            tint: draft.tint == folder.tint ? null : () => draft.tint,
            emoji: draft.emoji == folder.emoji ? null : () => draft.emoji,
            expected: baseline,
            isCurrent: owned,
          );
        } on FolderSyncFailure catch (error) {
          if (owned() && error.code == 'session-folders/conflict') {
            // Keep the editor/draft open. A second explicit Save acknowledges
            // the refreshed metadata; there is never an automatic replay.
            baseline = ref.read(drawerViewProvider).byId(folder.id) ?? baseline;
          }
          rethrow;
        }
      },
    );
  });
}

Future<void> folderActionsFlow(
  BuildContext context,
  WidgetRef ref,
  DrawerFolder folder, {
  VoidCallback? onNewChat,
}) async {
  await _folderAction<void>(context, ref, (owned) async {
    final action = await showFolderActionSheet(context, folder);
    if (!context.mounted || action == null || !owned()) return;
    switch (action) {
      case FolderAction.newChat:
        if (!ref.read(drawerViewProvider).foldersWritable) throw const FolderSyncFailure('offline');
        if (ref.read(drawerViewProvider).byId(folder.id) == null) return;
        ref.read(currentSessionProvider.notifier).select(null);
        ref.read(pendingSessionFolderProvider.notifier).select(folder.id);
        onNewChat?.call();
      case FolderAction.edit:
        await editFolderFlow(context, ref, folder);
      case FolderAction.delete:
        Feel.thud();
        final view = ref.read(drawerViewProvider.notifier);
        final removed = await view.deleteFolder(folder.id, isCurrent: owned);

        if (removed == null || !context.mounted || !owned()) return;
        await _folderUndo(
          context,
          isIosApp ? appL10n.sidebarClassificationDeleted(folder.name) : appL10n.shellFolderDeleted(folder.name),
          owned,
          () => view.restoreFolder(removed.$1, removed.$2, isCurrent: owned),
        );
    }
  });
}

Future<void> moveToFolderFlow(BuildContext context, WidgetRef ref, List<String> ids) async {
  if (ids.isEmpty) return;
  await _folderAction<void>(context, ref, (owned) async {
    final view = ref.read(drawerViewProvider);
    if (!view.foldersWritable) throw const FolderSyncFailure('offline');
    final notifier = ref.read(drawerViewProvider.notifier);
    final selection = ref.read(drawerSelectionProvider.notifier);
    final before = {for (final id in ids) id: view.folderOf[id]};
    final homes = before.values.toSet();
    final listed = {for (final s in ref.read(drawerScopeProvider)?.sessions ?? const <SessionSummary>[]) s.sessionId};
    final pick = await showMoveToFolderSheet(
      context,
      folders: view.folders,
      counts: {for (final f in view.folders) f.id: f.sessionIds.where(listed.contains).length},
      currentFolder: homes.length == 1 ? homes.first : null,
      anyFiled: homes.any((h) => h != null),
    );
    if (!context.mounted || pick == null || !owned()) return;
    final String? target;
    final Map<String, String?> previous;
    switch (pick) {
      case PickNewFolder():
        target = await createFolderFlow(context, ref, sessionIds: ids);
        if (target == null || !owned()) return;
        previous = before;
      case PickFolder(:final folderId):
        target = folderId;
        previous = await notifier.moveSessions(ids, target, isCurrent: owned);
      case PickNoFolder():
        target = null;
        previous = await notifier.moveSessions(ids, null, isCurrent: owned);
    }
    if (!owned() || !context.mounted) return;
    selection.end();
    final name = ref.read(drawerViewProvider).byId(target)?.name;
    await _folderUndo(
      context,
      isIosApp
          ? name == null
                ? appL10n.sidebarClassificationUnassigned
                : appL10n.sidebarClassificationAssigned(name)
          : name == null
          ? appL10n.shellMovedOutOfFolder
          : appL10n.shellMovedToFolder(name),
      owned,
      () => notifier.restoreAssignments(previous, isCurrent: owned),
    );
  });
}

/// Bulk 置顶: pins the chosen conversations, or unpins them when all are
/// pinned already.
Future<void> pinSelectionFlow(BuildContext context, WidgetRef ref) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final chosen = container.read(drawerSelectionProvider);
  final ids = chosen?.toList() ?? const [];
  if (ids.isEmpty) return;
  final selectedHost = container.read(activeHostProvider);
  final connection = container.read(readListLiveConnectionProvider);
  if (connection == null) return;
  final generation = connection.client.mux.generation;
  final ready = connection.client.mux.lastReadyGenerationNumber;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final route = ModalRoute.of(context);
  final registry = container.read(workspacesProvider.notifier);
  final selection = container.read(drawerSelectionProvider.notifier);
  final pinned = container.read(workspacesProvider).pinnedSessionIds.toSet();
  final unpin = ids.every(pinned.contains);
  // A return to A cannot revive a batch retired while B was selected. Keep
  // ownership independent of the drawer widget, which can close mid-request.
  var retired = false;
  final hostChanges = container.listen(activeHostProvider, (_, next) {
    if (next != selectedHost) retired = true;
  });
  final liveChanges = container.listen(readListLiveConnectionProvider, (_, next) {
    if (!identical(next, connection)) retired = true;
  });
  bool owned() {
    if (retired || hostChanges.closed || liveChanges.closed) return false;
    try {
      final host = hostChanges.read();
      final live = liveChanges.read();
      return !retired &&
          !hostChanges.closed &&
          !liveChanges.closed &&
          host == selectedHost &&
          identical(live, connection) &&
          identical(connection.client.mux.generation, generation) &&
          connection.client.mux.lastReadyGenerationNumber == ready;
    } on StateError {
      // A synchronous dependency notification can dispose the scope while a
      // subscription read is flushing. An unavailable owner cannot continue.
      retired = true;
      return false;
    }
  }

  var done = 0;
  try {
    // Pinned last ends up first: preserve the original bottom-up order.
    for (final id in unpin ? ids : ids.reversed.where((id) => !pinned.contains(id))) {
      if (!owned()) return;
      try {
        await (unpin ? registry.unpinSession(id) : registry.pinSession(id));
        if (!owned()) return;
        done++;
      } catch (_) {
        if (!owned()) return;
        // Count a same-owner failure below and continue the requested batch.
      }
    }
    if (!owned() || !identical(container.read(drawerSelectionProvider), chosen)) return;
    selection.end();
    // Ending selection may synchronously create a new selection or switch Host.
    if (!owned() ||
        container.read(drawerSelectionProvider) != null ||
        !context.mounted ||
        messenger == null ||
        !messenger.mounted ||
        !(route?.isCurrent ?? true)) {
      return;
    }
    if (done == 0) {
      _toast(messenger, unpin ? appL10n.shellUnpinFailed : appL10n.shellPinFailed);
      return;
    }
    messenger.showBriefNotice(unpin ? appL10n.shellChatsUnpinned(done) : appL10n.shellChatsPinned(done));
  } finally {
    hostChanges.close();
    liveChanges.close();
  }
}

/// Bulk 归档: one undo window for the selected batch; running work stops when
/// it is archived.
Future<void> archiveSelectionFlow(BuildContext context, WidgetRef ref) async {
  final selection = ref.read(drawerSelectionProvider);
  final ids = selection?.toList() ?? const <String>[];
  if (ids.isEmpty) return;
  final running = {
    for (final s in ref.read(sessionsProvider).value ?? const <SessionSummary>[])
      if (s.running) s.sessionId,
  };
  final text = ids.any(running.contains)
      ? appL10n.shellChatsStoppedArchived(ids.length)
      : appL10n.shellChatsArchived(ids.length);
  final host = ref.read(activeHostProvider);
  final connection = ref.read(activeConnectionProvider).value;
  final generation = connection?.client.mux.generation;
  final readyGeneration = connection?.client.mux.lastReadyGenerationNumber;
  unawaited(scheduleArchiveNotice(context, ref, ids, text));
  // Scheduling clears the current conversation synchronously. A listener may
  // change Host or start a new selection, even with exactly the same IDs.
  if (!context.mounted ||
      ref.read(activeHostProvider) != host ||
      !identical(ref.read(activeConnectionProvider).value, connection) ||
      !identical(connection?.client.mux.generation, generation) ||
      connection?.client.mux.lastReadyGenerationNumber != readyGeneration ||
      !identical(ref.read(drawerSelectionProvider), selection)) {
    return;
  }
  ref.read(drawerSelectionProvider.notifier).end();
}

// ── 手动排序 in the workspace groups ─────────────────────────────────────────

/// Moves [sessionId] before [beforeId] (null: to the end) in [workspaceId]'s
/// 手动排序 order, kept on this phone as DSH Web keeps its own in the
/// browser (the Host's `workspace/insertSessionBefore` order is read by
/// neither). False when it could not be kept (the host changed meanwhile).
Future<bool> moveRowFlow(
  BuildContext context,
  WidgetRef ref,
  String workspaceId,
  String sessionId, {
  String? beforeId,
}) {
  final order = drawerGroupOrders(ref.read)[workspaceId] ?? const <String>[];
  return ref.read(drawerViewProvider.notifier).moveInGroup(workspaceId, order, sessionId, beforeId: beforeId);
}

/// 上移一位 / 下移一位 / 移到最前 / 移到最后 ([delta]: -1, +1, [rowMoveFirst],
/// [rowMoveLast]) inside the row's zone of its workspace group.
Future<RowActionResult> moveRowByFlow(
  BuildContext context,
  WidgetRef ref,
  String workspaceId,
  String sessionId, {
  required int delta,
}) => moveRow(ref, workspaceId, sessionId, delta: delta);
