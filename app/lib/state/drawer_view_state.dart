// How the drawer organises a host's conversations: user folders (with a
// colour or emoji mark, collapsible, reorderable), a sort order, quiet status
// filters and multi-select.
//
// The host is the authority for shared folders. Preferences retain the legacy
// local document, an exact migration backup and an owner-scoped display cache.
// Layout and collapse remain local; a conversation is in at most one folder.
//
// Folders show in both layouts the same way: 置顶, the folders, then the rest
// (by day, or by workspace). A conversation in a folder shows only there.

import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/l10n.dart';
import '../platform/platform_caps.dart' show isIosApp;
import 'bots_state.dart';
import 'connection_state.dart';
import 'hosts_state.dart';
import 'read_list_cache.dart';
import 'read_list_identity.dart';
import 'session_attention_state.dart';
import 'session_created_state.dart';
import 'session_folder_sync.dart';
import 'sessions_state.dart';
import 'workspaces_state.dart';

// ── Folders ──────────────────────────────────────────────────────────────────

/// One user folder. [tint] indexes `DshColors.identity` (0–7); [emoji]
/// replaces the folder glyph. Neither: the plain folder glyph.
class DrawerFolder {
  const DrawerFolder({
    required this.id,
    required this.name,
    this.tint,
    this.emoji,
    this.collapsed = false,
    this.sessionIds = const [],
  });

  static DrawerFolder? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final name = json['name'];
    if (id is! String || id.isEmpty || name is! String || name.trim().isEmpty) return null;
    final tint = json['tint'];
    final emoji = json['emoji'];
    final ids = json['sessions'];
    return DrawerFolder(
      id: id,
      name: name.trim(),
      tint: tint is int && tint >= 0 && tint < markTints ? tint : null,
      emoji: emoji is String && emoji.isNotEmpty ? emoji : null,
      collapsed: json['collapsed'] == true,
      sessionIds: ids is List ? ids.whereType<String>().toList() : const [],
    );
  }

  /// Hues a folder can take (the identity palette).
  static const markTints = 8;

  final String id;
  final String name;
  final int? tint;
  final String? emoji;
  final bool collapsed;

  /// Members, most recently added first.
  final List<String> sessionIds;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'tint': ?tint,
    'emoji': ?emoji,
    if (collapsed) 'collapsed': true,
    'sessions': sessionIds,
  };

  DrawerFolder copyWith({
    String? name,
    int? Function()? tint,
    String? Function()? emoji,
    bool? collapsed,
    List<String>? sessionIds,
  }) => DrawerFolder(
    id: id,
    name: name ?? this.name,
    tint: tint == null ? this.tint : tint(),
    emoji: emoji == null ? this.emoji : emoji(),
    collapsed: collapsed ?? this.collapsed,
    sessionIds: sessionIds ?? this.sessionIds,
  );
}

/// The drawer's list order (DSH Web's 排序方式, plus 创建时间).
enum DrawerSort {
  /// 最近更新: latest activity first (the host's `updatedAt`), as DSH Web.
  activity,

  /// 创建时间: newest conversation first (time of its first event).
  created,

  /// 手动排序: inside a workspace group, the order dragged on this phone
  /// ([DrawerView.manualOrder]; DSH Web keeps its own in the browser, the
  /// Host keeps none). Elsewhere as [activity].
  manual,
}

/// How the list below 正在发生 is laid out (DSH Web's 分组方式).
enum DrawerLayout {
  /// 单列表: 置顶, folders, then the rest by day.
  time,

  /// 按工作区: 置顶 in each group, folders, then one collapsible group per
  /// workspace, then 未分组.
  tree,

  /// 按工作区树: as [tree], a workspace inside another registered one's
  /// directory nested under it.
  nested,
}

/// Native browsing has one stable structure, independent of the browser's
/// grouping controls or this device's old layout preference. The internal
/// workspace renderer is only reused for its existing unfiled-row drag order.
DrawerLayout resolveDrawerPresentation({
  required DrawerLayout saved,
  required bool native,
  required bool manualWorkspace,
}) => native ? (manualWorkspace ? DrawerLayout.tree : DrawerLayout.time) : saved;

/// Dragging is meaningful only in one workspace's unfiltered list (the row's
/// live/read-only lease still gates writes). Other native scopes show a
/// chronological projection without erasing saved order.
final canManuallySortDrawerProvider = Provider<bool>(
  (ref) =>
      !isIosApp ||
      (ref.watch(selectedWorkspaceIdProvider) != null && ref.watch(drawerFilterProvider) == DrawerFilter.all),
);

final effectiveDrawerSortProvider = Provider<DrawerSort>((ref) {
  final saved = ref.watch(drawerViewProvider.select((view) => view.sort));
  return isIosApp && saved == DrawerSort.manual && !ref.watch(canManuallySortDrawerProvider)
      ? DrawerSort.activity
      : saved;
});

final drawerPresentationLayoutProvider = Provider<DrawerLayout>(
  (ref) => resolveDrawerPresentation(
    saved: ref.watch(drawerViewProvider.select((view) => view.layout)),
    native: isIosApp,
    manualWorkspace:
        ref.watch(effectiveDrawerSortProvider) == DrawerSort.manual && ref.watch(canManuallySortDrawerProvider),
  ),
);

/// The drawer's view of one host: folders in display order, the sort, the
/// legacy layout and workspace folds (retained without rewriting on iOS).
class DrawerView {
  const DrawerView({
    this.loaded = false,
    this.folders = const [],
    this.sort = DrawerSort.activity,
    this.layout = DrawerLayout.time,
    this.collapsedWorkspaces = const {},
    this.manualOrder = const {},
    this.folderSyncMode = FolderSyncMode.localUnchecked,
    this.folderSyncError,
  });

  factory DrawerView.fromJson(Object? json) {
    final map = json is Map ? json : const {};
    final folders = map['folders'];
    final collapsed = map['collapsedWorkspaces'];
    final manual = map['manualOrder'];
    final seen = <String>{};
    return DrawerView(
      loaded: true,
      folders: [
        if (folders is List)
          for (final raw in folders)
            if (DrawerFolder.fromJson(raw) case final f? when seen.add(f.id)) f,
      ],
      sort: switch (map['sort']) {
        'created' => DrawerSort.created,
        'manual' => DrawerSort.manual,
        _ => DrawerSort.activity,
      },
      // Missing or unknown (older builds): the time layout, as before.
      layout: switch (map['layout']) {
        'tree' => DrawerLayout.tree,
        'nested' => DrawerLayout.nested,
        _ => DrawerLayout.time,
      },
      collapsedWorkspaces: {
        if (collapsed is List)
          for (final id in collapsed)
            if (id is String && id.isNotEmpty) id,
      },
      manualOrder: {
        if (manual is Map)
          for (final MapEntry(:key, :value) in manual.entries)
            if (key is String && value is List)
              key: [
                for (final id in value)
                  if (id is String) id,
              ],
      },
    );
  }

  final bool loaded;
  final List<DrawerFolder> folders;
  final DrawerSort sort;
  final DrawerLayout layout;

  /// Workspace ids whose group is folded in the tree.
  final Set<String> collapsedWorkspaces;

  /// 手动排序: workspace id → its conversations in the order dragged on this
  /// phone. Ids not in it (new ones) come first, newest first.
  final Map<String, List<String>> manualOrder;
  final FolderSyncMode folderSyncMode;
  final String? folderSyncError;
  bool get foldersWritable =>
      folderSyncMode == FolderSyncMode.localUnchecked ||
      folderSyncMode == FolderSyncMode.local ||
      folderSyncMode == FolderSyncMode.shared;

  Map<String, Object?> toJson() => {
    'folders': [for (final f in folders) f.toJson()],
    'sort': sort.name,
    // Written only when set, so a view stored by this build reads the same
    // in an older one.
    if (layout != DrawerLayout.time) 'layout': layout.name,
    if (collapsedWorkspaces.isNotEmpty) 'collapsedWorkspaces': collapsedWorkspaces.toList(),
    if (manualOrder.isNotEmpty) 'manualOrder': manualOrder,
  };

  DrawerFolder? byId(String? id) {
    if (id == null) return null;
    for (final f in folders) {
      if (f.id == id) return f;
    }
    return null;
  }

  /// Conversation id → the folder it is in.
  Map<String, String> get folderOf => {
    for (final f in folders)
      for (final id in f.sessionIds) id: f.id,
  };

  DrawerView copyWith({
    List<DrawerFolder>? folders,
    DrawerSort? sort,
    DrawerLayout? layout,
    Set<String>? collapsedWorkspaces,
    Map<String, List<String>>? manualOrder,
    FolderSyncMode? folderSyncMode,
    String? Function()? folderSyncError,
  }) => DrawerView(
    loaded: loaded,
    folders: folders ?? this.folders,
    sort: sort ?? this.sort,
    layout: layout ?? this.layout,
    collapsedWorkspaces: collapsedWorkspaces ?? this.collapsedWorkspaces,
    manualOrder: manualOrder ?? this.manualOrder,
    folderSyncMode: folderSyncMode ?? this.folderSyncMode,
    folderSyncError: folderSyncError == null ? this.folderSyncError : folderSyncError(),
  );
}

/// [DrawerView] of the active host, in shared preferences.
class DrawerViewController extends Notifier<DrawerView> {
  String _key = '';
  Future<void> _loading = Future.value();
  Future<void> _synchronizing = Future.value();
  void Function()? _attachFolderSync;
  SessionFolderSync? _sync;
  Map<String, Object?> _legacyDocument = {};
  final Map<String, bool> _folderCollapsed = {};

  /// Preferences key of [host]'s view.
  static String keyFor(HostRef host) => 'drawer.view.${host.kind.name}.${host.id}';

  /// Longest folder name, in code points: what the shared folders plugin
  /// (and DSH Web) accept.
  static const maxName = 64;

  @override
  DrawerView build() {
    final r = ref;
    final host = r.watch(activeHostProvider);
    final key = keyFor(host);
    _key = key;
    _legacyDocument = {};
    _folderCollapsed.clear();
    late final SessionFolderSync sync;
    sync = SessionFolderSync(
      key: key,
      onChanged: () {
        if (!r.mounted || !identical(_sync, sync) || !state.loaded) return;
        final shared = sync.snapshot;
        state = state.copyWith(
          folders: sync.mode == FolderSyncMode.forbidden || shared == null && sync.hasSharedHistory
              ? const []
              : shared == null
              ? null
              : [
                  for (final f in shared.folders)
                    DrawerFolder(
                      id: f.id,
                      name: f.name,
                      tint: f.tint,
                      emoji: f.emoji,
                      sessionIds: f.sessionIds,
                      collapsed: _folderCollapsed[f.id] ?? f.sessionIds.isEmpty,
                    ),
                ],
          folderSyncMode: sync.mode,
          folderSyncError: () => sync.errorCode,
        );
      },
    );
    _sync = sync;
    _loading = _load(key, sync);
    _synchronizing = Future.value();
    DshClient? muxClient;
    var bound = false;
    var identityBound = false;
    StreamSubscription<DshConnectionState>? muxSubscription;
    void reconnect() {
      // Capture before awaiting preferences, not after a host/client switch.
      final live = r.exists(activeConnectionProvider) ? r.read(readListLiveConnectionProvider) : null;
      final connection = live?.client.mux.state == DshConnectionState.connected && live?.client.mux.generation != null
          ? live
          : null;
      if (!identityBound && (connection != null || r.exists(readListIdentityProvider))) {
        identityBound = true;
        r.listen(readListIdentityProvider, (_, _) => reconnect());
      }
      final identity = identityBound ? r.read(readListIdentityProvider) : null;
      final generation = connection?.client.mux.generation;
      final ready = connection?.client.mux.lastReadyGenerationNumber;
      if (!identical(muxClient, live?.client)) {
        final old = muxSubscription;
        if (old != null) unawaited(old.cancel());
        muxClient = live?.client;
        muxSubscription = muxClient?.mux.states.listen((_) {
          if (r.mounted && identical(_sync, sync)) reconnect();
        });
      }
      bool owned() =>
          r.mounted &&
          identical(_sync, sync) &&
          r.read(activeHostProvider) == host &&
          (!identityBound || r.read(readListIdentityProvider) == identity) &&
          (!bound || identical(r.read(readListLiveConnectionProvider), live)) &&
          identical(connection?.client.mux.generation, generation) &&
          connection?.client.mux.lastReadyGenerationNumber == ready;
      _synchronizing = _loading.then((_) async {
        if (!owned()) return;
        await sync.connect(
          connection == null ? null : FolderSyncRemote.client(connection.client),
          identity: identity?.digest,
          isCurrent: owned,
        );
      });
      unawaited(_synchronizing);
    }

    void attach() {
      if (bound) return;
      if (r.exists(activeConnectionProvider)) {
        bound = true;
        r.listen(readListLiveConnectionProvider, (_, _) => reconnect());
      }
      reconnect();
    }

    _attachFolderSync = attach;
    r.onDispose(() {
      sync.dispose();
      final sub = muxSubscription;
      if (sub != null) unawaited(sub.cancel());
    });
    // No state writes during provider construction.
    scheduleMicrotask(() {
      if (r.mounted && identical(_sync, sync)) attach();
    });
    return const DrawerView(folderSyncMode: FolderSyncMode.checking);
  }

  /// The chat UI calls this only after its normal connection observation.
  /// Reading folder preferences alone must never start a runtime/connection.
  void attachFolderSync() {
    scheduleMicrotask(() {
      if (ref.mounted) _attachFolderSync?.call();
    });
  }

  /// Explicit retry; never sends the cached folder list to the host.
  Future<void> retryFolderSync() async {
    ref.invalidateSelf();
  }

  /// Completes once the stored view has loaded.
  Future<void> ready() async {
    await _loading;
    await _synchronizing;
  }

  Future<void> _load(String key, SessionFolderSync sync) async {
    try {
      await sync.initialize();
      if (!ref.mounted || !identical(_sync, sync) || _key != key || state.loaded) return;
      final raw = sync.legacyRaw;
      _legacyDocument = raw == null ? {} : Map<String, Object?>.from(jsonDecode(raw) as Map);
      final collapsed = _legacyDocument['folderCollapsed'];
      if (collapsed is Map) {
        for (final entry in collapsed.entries) {
          if (entry.key is String && entry.value is bool) _folderCollapsed[entry.key as String] = entry.value as bool;
        }
      }
      final view = raw == null ? const DrawerView(loaded: true) : DrawerView.fromJson(_legacyDocument);
      for (final folder in view.folders) {
        // A stored fold on an empty folder may be just its default (empty
        // folders start folded): leave it unset so it opens once it fills.
        if (folder.collapsed && folder.sessionIds.isNotEmpty) _folderCollapsed.putIfAbsent(folder.id, () => true);
      }
      state = view.copyWith(
        folders: sync.hasSharedHistory
            ? const []
            : [
                for (final folder in view.folders)
                  folder.copyWith(collapsed: _folderCollapsed[folder.id] ?? folder.sessionIds.isEmpty),
              ],
        folderSyncMode: sync.mode,
      );
    } catch (_) {
      // Preserve damaged input/backup and lock writes. Never replace it with
      // an empty successful local baseline.
      if (ref.mounted && identical(_sync, sync) && !state.loaded) {
        state = const DrawerView(
          loaded: true,
          folderSyncMode: FolderSyncMode.unavailable,
          folderSyncError: 'local-data-invalid',
        );
      }
    }
  }

  /// Applies [change] once the stored view is in, so an early tap can't be
  /// undone by a late load.
  Future<void> _update(DrawerView Function(DrawerView view) change, {bool Function()? isCurrent}) async {
    final key = _key;
    final sync = _sync;
    await _loading;
    if (!ref.mounted || key != _key || !identical(_sync, sync) || (isCurrent != null && !isCurrent())) return;
    final changed = change(state);
    final next = changed.copyWith(
      folders: [for (final f in changed.folders) f.copyWith(collapsed: _folderCollapsed[f.id] ?? f.sessionIds.isEmpty)],
    );
    state = next;
    if (sync?.initialized != true) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!ref.mounted || key != _key || !identical(_sync, sync)) return;
      final document = next.toJson();
      // Shared folders are cached separately. Keep the import source intact
      // even when saving purely local sorting/collapse preferences.
      if (sync?.local != true) document['folders'] = _legacyDocument['folders'] ?? const [];
      if (sync?.local != true) document['folderCollapsed'] = _folderCollapsed;
      if (sync?.local == true) {
        _legacyDocument = document;
        sync!.legacyFolders = [for (final f in next.folders) f.toJson()];
      }
      await prefs.setString(key, jsonEncode(document));
    } catch (_) {
      // Kept in memory for this run.
    }
  }

  Future<void> _folderUpdate(
    DrawerView Function(DrawerView) change,
    List<Map<String, Object?>> Function() operations, {
    bool Function()? isCurrent,
  }) async {
    final sync = _sync;
    await ready();
    if (!ref.mounted || !identical(_sync, sync) || (isCurrent != null && !isCurrent())) return;
    if (sync?.local == true) {
      await _update(change, isCurrent: isCurrent);
    } else {
      if (sync == null) throw const FolderSyncFailure('offline');
      await sync.apply(operations(), isCurrent: isCurrent);
    }
  }

  static Map<String, Object?> _sharedFolder(DrawerFolder folder) => {
    'id': folder.id,
    'name': folder.name,
    'tint': ?folder.tint,
    'emoji': ?folder.emoji,
    'sessionIds': folder.sessionIds,
  };

  String _newId() => 'f${SessionFolderSync.newId()}';

  /// Adds a folder at the top and moves [sessionIds] into it; returns its id,
  /// or null when the originating action no longer belongs to this Host.
  Future<String?> createFolder(
    String name, {
    int? tint,
    String? emoji,
    Iterable<String> sessionIds = const [],
    bool Function()? isCurrent,
  }) async {
    final sync = _sync;
    final id = _newId();
    final members = sessionIds.toSet();
    final folder = DrawerFolder(id: id, name: _clean(name), tint: tint, emoji: emoji, sessionIds: members.toList());
    await _folderUpdate(
      (view) {
        final created = id;
        final members = sessionIds.toSet();
        return view.copyWith(
          folders: [
            DrawerFolder(id: created, name: _clean(name), tint: tint, emoji: emoji, sessionIds: members.toList()),
            for (final f in view.folders) _without(f, members),
          ],
        );
      },
      () => [
        {'type': 'create', 'folder': _sharedFolder(folder)},
      ],
      isCurrent: isCurrent,
    );
    return ref.mounted && identical(_sync, sync) && (isCurrent?.call() ?? true) ? id : null;
  }

  void _expectMetadata(String id, DrawerFolder? expected) {
    if (expected == null) return;
    final current = state.byId(id);
    if (current == null) throw const FolderSyncFailure('session-folders/not-found');
    if (current.name != expected.name || current.tint != expected.tint || current.emoji != expected.emoji) {
      throw const FolderSyncFailure('session-folders/conflict');
    }
  }

  /// Renames or re-marks a folder. Pass `() => null` to clear a mark.
  Future<void> updateFolder(
    String id, {
    String? name,
    int? Function()? tint,
    String? Function()? emoji,
    DrawerFolder? expected,
    bool Function()? isCurrent,
  }) => _folderUpdate(
    (view) {
      _expectMetadata(id, expected);
      return view.copyWith(
        folders: [
          for (final f in view.folders)
            if (f.id == id) f.copyWith(name: name == null ? null : _clean(name), tint: tint, emoji: emoji) else f,
        ],
      );
    },
    () {
      _expectMetadata(id, expected);
      return [
        {
          'type': 'update',
          'folderId': id,
          if (name != null) 'name': _clean(name),
          if (tint != null) 'tint': tint(),
          if (emoji != null) 'emoji': emoji(),
        },
      ];
    },
    isCurrent: isCurrent,
  );

  /// Removes a folder (its conversations stay); returns it and where it was,
  /// for [restoreFolder].
  Future<(DrawerFolder, int)?> deleteFolder(String id, {bool Function()? isCurrent}) async {
    final key = _key;
    await _loading;
    if (key != _key || (isCurrent != null && !isCurrent())) return null;
    final index = state.folders.indexWhere((f) => f.id == id);
    if (index < 0) return null;
    final folder = state.folders[index];
    await _folderUpdate(
      (view) => view.copyWith(folders: [...view.folders]..removeWhere((f) => f.id == id)),
      () => [
        {'type': 'delete', 'folderId': id},
      ],
      isCurrent: isCurrent,
    );
    return (folder, index);
  }

  /// Puts a deleted folder back. Conversations filed elsewhere since stay
  /// where they are now.
  Future<void> restoreFolder(DrawerFolder folder, int index, {bool Function()? isCurrent}) => _folderUpdate(
    (view) {
      if (view.byId(folder.id) != null) return view;
      final taken = view.folderOf;
      final restored = folder.copyWith(
        sessionIds: [
          for (final id in folder.sessionIds)
            if (!taken.containsKey(id)) id,
        ],
      );
      final folders = [...view.folders]..insert(index.clamp(0, view.folders.length), restored);
      return view.copyWith(folders: folders);
    },
    () => [
      {
        'type': 'restore',
        'folder': _sharedFolder(folder),
        'beforeId': index < state.folders.length ? state.folders[index.clamp(0, state.folders.length - 1)].id : null,
      },
    ],
    isCurrent: isCurrent,
  );

  Future<void> setCollapsed(String id, bool collapsed) => _update(
    (view) => view.copyWith(
      folders: [
        for (final f in view.folders)
          if (f.id == id) f.copyWith(collapsed: _folderCollapsed[id] = collapsed) else f,
      ],
    ),
  );

  Future<void> toggleCollapsed(String id) async {
    await _loading;
    final folder = state.byId(id);
    if (folder != null) await setCollapsed(id, !folder.collapsed);
  }

  /// Moves [ids] into [folderId] (null: out of any folder). Returns where
  /// each one was before, for [restoreAssignments].
  Future<Map<String, String?>> moveSessions(
    Iterable<String> ids,
    String? folderId, {
    bool Function()? isCurrent,
  }) async {
    final key = _key;
    await _loading;
    if (key != _key || (isCurrent != null && !isCurrent())) return const {};
    final moving = ids.toList();
    final before = state.folderOf;
    final previous = {for (final id in moving) id: before[id]};
    if (folderId != null && state.byId(folderId) == null) return const {};
    final set = moving.toSet();
    await _folderUpdate(
      (view) => view.copyWith(
        folders: [
          for (final f in view.folders)
            if (f.id == folderId)
              f.copyWith(
                sessionIds: [
                  ...moving,
                  for (final id in f.sessionIds)
                    if (!set.contains(id)) id,
                ],
              )
            else
              _without(f, set),
        ],
      ),
      () => [
        {'type': 'assign', 'sessionIds': moving, 'folderId': folderId},
      ],
      isCurrent: isCurrent,
    );
    return previous;
  }

  /// Puts conversations back where [moveSessions] found them.
  Future<void> restoreAssignments(Map<String, String?> previous, {bool Function()? isCurrent}) => _folderUpdate(
    (view) {
      final set = previous.keys.toSet();
      return view.copyWith(
        folders: [
          for (final f in view.folders)
            f.copyWith(
              sessionIds: [
                for (final MapEntry(:key, :value) in previous.entries)
                  if (value == f.id && !f.sessionIds.contains(key)) key,
                for (final id in f.sessionIds)
                  if (!set.contains(id) || previous[id] == f.id) id,
              ],
            ),
        ],
      );
    },
    () => [
      for (final folder in previous.values.toSet())
        {
          'type': 'assign',
          'folderId': folder,
          'sessionIds': [
            for (final entry in previous.entries)
              if (entry.value == folder) entry.key,
          ],
        },
    ],
    isCurrent: isCurrent,
  );

  /// Moves the folder at [oldIndex] to [newIndex] (its index once moved).
  Future<void> reorderFolders(int oldIndex, int newIndex) => _folderUpdate(
    (view) {
      if (oldIndex < 0 || oldIndex >= view.folders.length) return view;
      final folders = [...view.folders];
      final moved = folders.removeAt(oldIndex);
      folders.insert(newIndex.clamp(0, folders.length), moved);
      return view.copyWith(folders: folders);
    },
    () {
      final folders = [...state.folders];
      if (oldIndex < 0 || oldIndex >= folders.length) throw const FolderSyncFailure('session-folders/not-found');
      final moved = folders.removeAt(oldIndex);
      final index = newIndex.clamp(0, folders.length);
      return [
        {'type': 'reorder', 'folderId': moved.id, 'beforeId': index < folders.length ? folders[index].id : null},
      ];
    },
  );

  /// The list order. Switching to 手动排序 starts from the order on screen:
  /// [seed] (workspace id → its rows, from [drawerGroupOrders]) for the
  /// groups that have no order of their own yet.
  Future<void> setSort(DrawerSort sort, {Map<String, List<String>> seed = const {}}) => _update(
    (view) => view.copyWith(
      sort: sort,
      manualOrder: sort == DrawerSort.manual && seed.isNotEmpty
          ? {
              for (final MapEntry(:key, :value) in seed.entries)
                if (!view.manualOrder.containsKey(key)) key: value,
              ...view.manualOrder,
            }
          : null,
    ),
  );

  /// 手动排序: [sessionId] before [beforeId] (null: last) in [workspaceId]'s
  /// order, starting from [order] (the group's rows as shown). Kept on this
  /// phone only. False when the view changed host meanwhile.
  Future<bool> moveInGroup(String workspaceId, List<String> order, String sessionId, {String? beforeId}) async {
    final key = _key;
    await _update((view) {
      final next = [...order]..remove(sessionId);
      final at = beforeId == null ? -1 : next.indexOf(beforeId);
      next.insert(at < 0 ? next.length : at, sessionId);
      return view.copyWith(manualOrder: {...view.manualOrder, workspaceId: next});
    });
    return key == _key;
  }

  /// 单列表 / 按工作区 / 按工作区树, remembered per host.
  Future<void> setLayout(DrawerLayout layout) => _update((view) => view.copyWith(layout: layout));

  /// Folds or unfolds [workspaceId]'s group in the tree.
  Future<void> setWorkspaceCollapsed(String workspaceId, bool collapsed) => _update((view) {
    if (view.collapsedWorkspaces.contains(workspaceId) == collapsed) return view;
    return view.copyWith(
      collapsedWorkspaces: collapsed
          ? {...view.collapsedWorkspaces, workspaceId}
          : ({...view.collapsedWorkspaces}..remove(workspaceId)),
    );
  });

  Future<void> toggleWorkspaceCollapsed(String workspaceId) => _update(
    (view) => view.copyWith(
      collapsedWorkspaces: view.collapsedWorkspaces.contains(workspaceId)
          ? ({...view.collapsedWorkspaces}..remove(workspaceId))
          : {...view.collapsedWorkspaces, workspaceId},
    ),
  );

  /// Drops only confirmed deleted members, including the last session in a
  /// folder; unlike a guessed empty inventory this is authoritative.
  Future<void> forgetSessions(Set<String> ids, {required bool Function() isCurrent}) async {
    await _loading;
    // Shared integrity belongs to the host, including deletion cleanup.
    if (_sync?.local != true) return;
    await _update(
      (view) => view.copyWith(folders: [for (final folder in view.folders) _without(folder, ids)]),
      isCurrent: isCurrent,
    );
  }

  /// Drops members the host no longer has ([known]: every stored
  /// conversation, archived ones included, so an unarchive finds its folder).
  Future<void> forgetMissing(Set<String> known) async {
    await _loading;
    if (_sync?.local != true) return;
    final stale = state.folders.any((f) => f.sessionIds.any((id) => !known.contains(id)));
    if (!stale) return;
    await _update(
      (view) => view.copyWith(
        folders: [
          for (final f in view.folders)
            f.copyWith(
              sessionIds: [
                for (final id in f.sessionIds)
                  if (known.contains(id)) id,
              ],
            ),
        ],
      ),
    );
  }

  /// Whole characters (graphemes) up to [maxName] code points: the shared
  /// folders plugin counts code points (`Array.from`), and a cut never splits
  /// an emoji or an accent.
  static String _clean(String name) {
    final out = StringBuffer();
    var length = 0;
    for (final c in name.trim().characters) {
      length += c.runes.length;
      if (length > maxName) break;
      out.write(c);
    }
    return out.toString();
  }

  static DrawerFolder _without(DrawerFolder f, Set<String> ids) => f.sessionIds.any(ids.contains)
      ? f.copyWith(
          sessionIds: [
            for (final id in f.sessionIds)
              if (!ids.contains(id)) id,
          ],
        )
      : f;
}

final drawerViewProvider = NotifierProvider<DrawerViewController, DrawerView>(DrawerViewController.new);

// ── Filter and selection (this run only) ─────────────────────────────────────

/// The status capsules above the list.
enum DrawerFilter {
  all,
  running,
  pending,
  unread;

  String get label => switch (this) {
    all => appL10n.stateDrawerAll,
    running => appL10n.commonRunning,
    pending => appL10n.stateCordisPending,
    unread => appL10n.stateDrawerUnread,
  };
}

class DrawerFilterController extends Notifier<DrawerFilter> {
  @override
  DrawerFilter build() {
    // Another host: back to everything.
    ref.watch(activeHostProvider);
    return DrawerFilter.all;
  }

  void set(DrawerFilter filter) => state = filter;
}

final drawerFilterProvider = NotifierProvider<DrawerFilterController, DrawerFilter>(DrawerFilterController.new);

/// Multi-select: null when off, else the chosen conversation ids.
class DrawerSelectionController extends Notifier<Set<String>?> {
  @override
  Set<String>? build() {
    ref.watch(activeHostProvider);
    return null;
  }

  bool get active => state != null;

  /// Turns multi-select on, with [first] chosen.
  void start([String? first]) => state = {?first};

  void toggle(String id) {
    final current = state;
    if (current == null) return;
    state = current.contains(id) ? ({...current}..remove(id)) : {...current, id};
  }

  /// Chooses exactly [ids] (全选 / 取消全选).
  void setAll(Iterable<String> ids) {
    if (state != null) state = ids.toSet();
  }

  void end() => state = null;
}

final drawerSelectionProvider = NotifierProvider<DrawerSelectionController, Set<String>?>(
  DrawerSelectionController.new,
);

// ── What the list shows ──────────────────────────────────────────────────────

enum SessionDay { today, yesterday, thisWeek, earlier }

/// Calendar grouping in local time; weeks start on Monday.
SessionDay sessionDayOf(DateTime at, DateTime now) {
  final local = at.toLocal();
  // Compare calendar dates on a fixed-length day axis, including across DST.
  final today = DateTime.utc(now.year, now.month, now.day);
  final day = DateTime.utc(local.year, local.month, local.day);
  final diff = today.difference(day).inDays;
  if (diff <= 0) return SessionDay.today;
  if (diff == 1) return SessionDay.yesterday;
  final monday = today.subtract(Duration(days: today.weekday - DateTime.monday));
  if (!day.isBefore(monday)) return SessionDay.thisWeek;
  return SessionDay.earlier;
}

Map<SessionDay, String> get sessionDayLabels => {
  SessionDay.today: appL10n.stateDrawerToday,
  SessionDay.yesterday: appL10n.commonYesterday,
  SessionDay.thisWeek: appL10n.stateDrawerThisWeek,
  SessionDay.earlier: appL10n.stateDrawerEarlier,
};

/// The drawer's conversations of the active host after the workspace scope,
/// with DS Bot's own conversations split out (they fold into one row).
class DrawerScope {
  const DrawerScope({
    required this.sessions,
    required this.bots,
    required this.scoped,
    this.readOnly = false,
    this.status = ReadListStatus.current,
    this.workspaceLabel,
  });

  /// Listed conversations, newest activity first.
  final List<SessionSummary> sessions;

  /// DS Bot's conversations in scope.
  final List<SessionSummary> bots;

  /// A workspace is selected (folders without members in it are hidden).
  final bool scoped;
  final bool readOnly;
  final ReadListStatus status;

  /// Display text only, never a workspace path or an edit/create target.
  final String? workspaceLabel;
}

/// Null until the list (and a selected workspace's members) have arrived.
final drawerScopeProvider = Provider<DrawerScope?>((ref) {
  final sessions = ref.watch(sessionsProvider);
  final all = sessions.value;
  final identity = ref.watch(readListIdentityProvider);
  final connection = ref.watch(readListLiveConnectionProvider);
  final cache = ref.watch(readListCacheProvider);
  ref.watch(readListCacheChangesProvider);
  final prefs = ref.watch(workspacePrefsProvider);
  final registry = ref.watch(workspacesProvider);
  final registryCurrent = cache.current(registry, identity, connection?.client);
  final workspace = ref.watch(selectedWorkspaceProvider);
  final key = prefs.loaded
      ? readListKey(identity, ReadListKind.sessions, prefs.selected == null ? 'all' : 'workspace:${prefs.selected}')
      : null;
  final validSource = all != null && cache.current(all, identity, connection?.client);
  final activity = cache.refresh(ReadListKind.sessions, identity, all);
  final readOnly = sessions.isLoading || sessions.hasError || activity?.pending == true || activity?.failed == true;
  final status = sessions.hasError || activity?.failed == true
      ? ReadListStatus.failed
      : connection == null
      ? ReadListStatus.offline
      : ReadListStatus.updating;
  final pending = ref.watch(workspaceFilterPendingProvider);
  final workspaceKnown = prefs.selected == null || registryCurrent && registry.ready && workspace != null;
  if (!validSource || pending || !workspaceKnown || cache.origin(all) != null && !prefs.loaded) {
    final cached = cache.get<CachedSessions>(key);
    if (cached == null) return null;
    // Once a registry is known, deletion or a changed path/membership version
    // invalidates the old projection. Offline, only the exact last confirmed
    // selected workspace may be shown; never fall back to all sessions.
    if (prefs.selected != null &&
        registryCurrent &&
        registry.ready &&
        (workspace == null || readWorkspaceVersion(workspace) != cached.workspaceVersion)) {
      return null;
    }
    return DrawerScope(
      sessions: cached.sessions,
      bots: cached.bots,
      scoped: cached.scoped,
      readOnly: true,
      status: status,
      workspaceLabel: cached.workspaceLabel,
    );
  }
  // A workspace is selected but its members haven't arrived: wait rather
  // than flash every conversation.
  final members = workspace?.sessionIds.toSet();
  final archived = registryCurrent && registry.ready ? registry.archivedSessionIds.toSet() : const <String>{};
  final inScope = [
    for (final s in all)
      if (!archived.contains(s.sessionId) && (members == null || members.contains(s.sessionId))) s,
  ];
  final botOwned = ref.watch(dsBotOwnedSessionsProvider);
  final result = DrawerScope(
    sessions: [
      for (final s in inScope)
        if (!botOwned.contains(s.sessionId)) s,
    ],
    bots: [
      for (final s in inScope)
        if (botOwned.contains(s.sessionId)) s,
    ],
    scoped: workspace != null,
    readOnly: readOnly,
    status: readOnly ? status : ReadListStatus.current,
    workspaceLabel: workspace == null
        ? null
        : workspace.title.trim().isNotEmpty
        ? workspace.title.trim()
        : workspaceTitle(workspace),
  );
  // A workspace baseline also supplies the archived set. Do not cache a
  // partial pre-baseline session list or an unconfirmed membership.
  if (!result.readOnly && registry.ready && registryCurrent) {
    final version = workspace == null ? null : readWorkspaceVersion(workspace);
    if (workspace != null && version == null ||
        result.sessions.length + result.bots.length > ReadListData.maxRows ||
        (result.workspaceLabel?.length ?? 0) > 512) {
      cache.invalidate(key);
      return result;
    }
    var units = 0;
    for (final row in result.sessions.followedBy(result.bots)) {
      units += row.sessionId.length;
      if (row.sessionId.length > 256 || units > ReadListData.maxIdentityUnits) {
        cache.invalidate(key);
        return result;
      }
    }
    cache.put(
      key,
      all,
      () => CachedSessions(
        sessions: result.sessions,
        bots: result.bots,
        workspaceVersion: version,
        scoped: result.scoped,
        workspaceLabel: result.workspaceLabel,
      ),
      // The registry can deliver an archive frame before SessionsController's
      // independent subscription. Include the actual visible membership, not
      // only the original list revision or selected workspace version.
      projection: ReadListIdentity.of([
        version,
        result.workspaceLabel,
        [for (final row in result.sessions) row.sessionId],
        [for (final row in result.bots) row.sessionId],
      ]).digest,
    );
  }
  return result;
});

/// One block of the drawer list.
///
/// Not `sealed` while the tree blocks ([WorkspaceBlock], [LooseBlock]) are
/// new: a list that switches over the time layout's blocks keeps compiling
/// and simply has nothing to draw for them (only the tree layout makes them).
abstract class DrawerBlock {
  const DrawerBlock(this.items);

  final List<SessionSummary> items;
}

/// Pinned conversations that are in no folder.
final class PinnedBlock extends DrawerBlock {
  const PinnedBlock(super.items);
}

/// A folder and its members in scope (pinned members first).
final class FolderBlock extends DrawerBlock {
  const FolderBlock(this.folder, super.items);

  final DrawerFolder folder;
}

/// The rest, by day of the sort key.
final class DayBlock extends DrawerBlock {
  const DayBlock(this.day, super.items);

  final SessionDay day;
}

/// A status filter's matches, flat (no folders or days).
final class FilteredBlock extends DrawerBlock {
  const FilteredBlock(this.filter, super.items);

  final DrawerFilter filter;
}

/// One workspace's group in the tree layouts. [items]: its pinned members
/// first ([pinnedCount] of them), then the rest, each part in the list's
/// order ([DrawerSort]). Members outside the drawer's scope (archived, DS
/// Bot, elsewhere) are left out; the group shows even when none are left.
final class WorkspaceBlock extends DrawerBlock {
  const WorkspaceBlock(
    this.workspace,
    super.items, {
    required this.pinnedCount,
    required this.collapsed,
    required this.runningCount,
    required this.canReorder,
    this.sectionTitle,
    this.depth = 0,
    this.children = const [],
  });

  final Workspace workspace;
  final int pinnedCount;

  /// 按工作区树: how deep it is nested (0: at the top).
  final int depth;

  /// 按工作区树: the workspaces nested right under it, shown between its
  /// header and its own rows.
  final List<WorkspaceBlock> children;

  /// Folded (its rows are not drawn; never when the workspace is selected).
  final bool collapsed;

  /// Members running now (the header's 「N 在跑」).
  final int runningCount;

  /// Rows may be dragged (手动排序 on a live, writable list and a ready
  /// registry; the order is kept on this phone).
  final bool canReorder;

  /// Set on the first group of a titled block of the workspace list (置顶 or
  /// a group name from the phone's workspace preferences): a heading above
  /// this group.
  final String? sectionTitle;

  /// The pinned zone and the rest.
  List<SessionSummary> get pinned => items.sublist(0, pinnedCount);
  List<SessionSummary> get unpinned => items.sublist(pinnedCount);
}

/// 未分组: conversations in scope that no workspace accounts, by the sort
/// key (newest first). Not reorderable.
final class LooseBlock extends DrawerBlock {
  const LooseBlock(super.items);
}

/// Whether [s] is listed under [filter]: the one rule both the list
/// ([drawerBlocks]) and the capsules' numbers ([drawerFilterCounts]) use.
/// [pending] and [unread] are keyed by top-level conversation id.
bool drawerFilterMatches(DrawerFilter filter, SessionSummary s, Map<String, PendingKind> pending, Set<String> unread) =>
    switch (filter) {
      DrawerFilter.all => true,
      DrawerFilter.running => s.running,
      DrawerFilter.pending => pending.containsKey(s.sessionId),
      DrawerFilter.unread => unread.contains(s.sessionId),
    };

/// How many of [sessions] each filter lists: always the row count
/// [drawerBlocks] gives that filter over the same inputs.
Map<DrawerFilter, int> drawerFilterCounts({
  required List<SessionSummary> sessions,
  required Map<String, PendingKind> pending,
  required Set<String> unread,
}) => {
  for (final filter in DrawerFilter.values)
    filter: sessions.where((s) => drawerFilterMatches(filter, s, pending, unread)).length,
};

/// [view]'s folders as blocks over [sorted] (the list's order): each with
/// its members, pinned ones first. Under a scope (a workspace chosen) a
/// folder with none of its members there is left out.
List<FolderBlock> _folderBlocks(List<SessionSummary> sorted, DrawerView view, Set<String> pinnedSet, bool scoped) {
  final folderOf = view.folderOf;
  final membersByFolder = <String, List<SessionSummary>>{};
  for (final s in sorted) {
    final folderId = folderOf[s.sessionId];
    if (folderId != null) membersByFolder.putIfAbsent(folderId, () => []).add(s);
  }
  return [
    for (final folder in view.folders)
      if (membersByFolder[folder.id] case final members when !(scoped && (members == null || members.isEmpty)))
        FolderBlock(folder, [
          for (final s in members ?? const <SessionSummary>[])
            if (pinnedSet.contains(s.sessionId)) s,
          for (final s in members ?? const <SessionSummary>[])
            if (!pinnedSet.contains(s.sessionId)) s,
        ]),
  ];
}

/// The drawer list as blocks. Every conversation shows once: in its folder
/// if it has one, else under 置顶 if pinned, else under its day.
List<DrawerBlock> drawerBlocks({
  required List<SessionSummary> sessions,
  required List<String> pinnedIds,
  required DrawerView view,
  required DrawerFilter filter,
  required Map<String, PendingKind> pending,
  required Set<String> unread,
  required Map<String, DateTime> createdAt,
  required DateTime now,
  bool scoped = false,
}) {
  DateTime keyOf(SessionSummary s) =>
      view.sort == DrawerSort.created ? (createdAt[s.sessionId] ?? s.updatedAt) : s.updatedAt;
  final sorted =
      (filter == DrawerFilter.all
            ? [...sessions]
            : sessions.where((s) => drawerFilterMatches(filter, s, pending, unread)).toList())
        ..sort((a, b) {
          final byKey = keyOf(b).compareTo(keyOf(a));
          return byKey != 0 ? byKey : a.sessionId.compareTo(b.sessionId);
        });
  if (filter != DrawerFilter.all) {
    return [FilteredBlock(filter, sorted)];
  }
  final folderOf = view.folderOf;
  final pinnedSet = pinnedIds.toSet();
  final byId = {for (final s in sorted) s.sessionId: s};
  final blocks = <DrawerBlock>[];
  final pinned = [
    for (final id in pinnedIds)
      if (byId[id] case final s? when !folderOf.containsKey(id)) s,
  ];
  if (pinned.isNotEmpty) blocks.add(PinnedBlock(pinned));
  blocks.addAll(_folderBlocks(sorted, view, pinnedSet, scoped));
  final days = <SessionDay, List<SessionSummary>>{};
  for (final s in sorted) {
    if (folderOf.containsKey(s.sessionId) || pinnedSet.contains(s.sessionId)) continue;
    days.putIfAbsent(sessionDayOf(keyOf(s), now), () => []).add(s);
  }
  for (final day in SessionDay.values) {
    if (days[day] case final items?) blocks.add(DayBlock(day, items));
  }
  return blocks;
}

/// A workspace path as DSH Web compares them: `/` separators, no trailing
/// one; case kept, links not followed.
String workspaceFolderPath(String path) {
  var p = path.replaceAll('\\', '/');
  while (p.length > 1 && p.endsWith('/')) {
    p = p.substring(0, p.length - 1);
  }
  return p;
}

/// 按工作区树: the registered path among [parents] that holds [path] most
/// closely (the longest one it starts with, plus a `/`), or null at the top.
/// Unregistered directories in between never show (DSH Web's
/// `owningParentFolder`).
String? owningParentFolder(String path, Iterable<String> parents) {
  final child = workspaceFolderPath(path);
  String? best;
  for (final raw in parents) {
    final root = workspaceFolderPath(raw);
    if (root == child || !child.startsWith('$root/')) continue;
    if (best == null || root.length > best.length) best = root;
  }
  return best;
}

/// The drawer list in the workspace layouts: the folders first (as in
/// [drawerBlocks], same order, members and folding), then one
/// [WorkspaceBlock] per workspace in [workspaces]' order (the display order,
/// the phone's pinned workspaces and groups already applied;
/// [sectionStarts] maps the first workspace of each titled block to its
/// heading), then a [LooseBlock] (未分组) for conversations no workspace
/// accounts (left out when empty).
///
/// * A status [filter] gives the same single [FilteredBlock] as [drawerBlocks].
/// * With [selectedWorkspaceId] (and that workspace in [workspaces]) only its
///   group is returned, never collapsed, and no [LooseBlock].
/// * In a group, pinned members come first, then the rest, each part by
///   [DrawerView.sort]: newest activity (or creation) first; 手动排序 by
///   [DrawerView.manualOrder], conversations it doesn't know yet first.
/// * [nested] (按工作区树): a workspace whose directory is inside another
///   registered one's goes in that group's [WorkspaceBlock.children]
///   ([owningParentFolder]); no section headings.
/// * Every conversation shows once: in its folder if it has one, else in the
///   first workspace accounting it, else in the [LooseBlock].
List<DrawerBlock> drawerTreeBlocks({
  required List<SessionSummary> sessions,
  required List<Workspace> workspaces,
  required List<String> pinnedIds,
  required DrawerView view,
  required DrawerFilter filter,
  required Map<String, PendingKind> pending,
  required Set<String> unread,
  required Map<String, DateTime> createdAt,
  required DateTime now,
  String? selectedWorkspaceId,
  bool readOnly = false,
  bool scoped = false,
  bool nested = false,
  Map<String, String> sectionStarts = const {},
}) {
  if (filter != DrawerFilter.all) {
    return drawerBlocks(
      sessions: sessions,
      pinnedIds: pinnedIds,
      view: view,
      filter: filter,
      pending: pending,
      unread: unread,
      createdAt: createdAt,
      now: now,
    );
  }
  DateTime keyOf(SessionSummary s) =>
      view.sort == DrawerSort.created ? (createdAt[s.sessionId] ?? s.updatedAt) : s.updatedAt;
  final sorted = [...sessions]
    ..sort((a, b) {
      final byKey = keyOf(b).compareTo(keyOf(a));
      return byKey != 0 ? byKey : a.sessionId.compareTo(b.sessionId);
    });
  final pinnedSet = pinnedIds.toSet();
  final folders = _folderBlocks(sorted, view, pinnedSet, scoped || selectedWorkspaceId != null);
  // Filed conversations show in their folder only; the rest in the first
  // workspace (display order) that accounts them.
  final filed = view.folderOf;
  final listed = {for (final s in sessions) s.sessionId};
  final owner = <String, String>{};
  for (final w in workspaces) {
    for (final id in w.sessionIds) {
      if (listed.contains(id) && !filed.containsKey(id)) owner.putIfAbsent(id, () => w.workspaceId);
    }
  }
  final members = <String, List<SessionSummary>>{};
  for (final s in sorted) {
    if (owner[s.sessionId] case final ws?) members.putIfAbsent(ws, () => []).add(s);
  }

  WorkspaceBlock group(
    Workspace w, {
    required bool collapsed,
    String? sectionTitle,
    int depth = 0,
    List<WorkspaceBlock> children = const [],
  }) {
    final own = drawerGroupOrder(
      members[w.workspaceId] ?? const [],
      view: view,
      workspaceId: w.workspaceId,
      pinnedSet: pinnedSet,
    );
    final pinnedCount = own.where((s) => pinnedSet.contains(s.sessionId)).length;
    return WorkspaceBlock(
      w,
      own,
      pinnedCount: pinnedCount,
      collapsed: collapsed,
      runningCount: own.where((s) => s.running).length,
      canReorder: !readOnly && view.sort == DrawerSort.manual,
      sectionTitle: sectionTitle,
      depth: depth,
      children: children,
    );
  }

  if (selectedWorkspaceId != null) {
    for (final w in workspaces) {
      if (w.workspaceId == selectedWorkspaceId) return [...folders, group(w, collapsed: false)];
    }
  }
  final List<WorkspaceBlock> groups;
  if (nested) {
    final paths = [for (final w in workspaces) w.path];
    final byPath = <String, Workspace>{};
    for (final w in workspaces) {
      byPath.putIfAbsent(workspaceFolderPath(w.path), () => w);
    }
    final kids = <String?, List<Workspace>>{};
    for (final w in workspaces) {
      final parent = owningParentFolder(w.path, paths);
      final parentId = parent == null ? null : byPath[parent]?.workspaceId;
      kids.putIfAbsent(parentId == w.workspaceId ? null : parentId, () => []).add(w);
    }
    WorkspaceBlock build(Workspace w, int depth) => group(
      w,
      collapsed: view.collapsedWorkspaces.contains(w.workspaceId),
      depth: depth,
      children: [for (final c in kids[w.workspaceId] ?? const <Workspace>[]) build(c, depth + 1)],
    );
    groups = [for (final w in kids[null] ?? const <Workspace>[]) build(w, 0)];
  } else {
    groups = [
      for (final w in workspaces)
        group(
          w,
          collapsed: view.collapsedWorkspaces.contains(w.workspaceId),
          sectionTitle: sectionStarts[w.workspaceId],
        ),
    ];
  }
  final loose = [
    for (final s in sorted)
      if (!filed.containsKey(s.sessionId) && !owner.containsKey(s.sessionId)) s,
  ];
  return [...folders, ...groups, if (loose.isNotEmpty) LooseBlock(loose)];
}

/// One workspace group's rows ([sorted]: in the list's sort order): pinned
/// first, then the rest; under 手动排序 each part follows the order kept for
/// [workspaceId], conversations not in it first (newest first).
List<SessionSummary> drawerGroupOrder(
  List<SessionSummary> sorted, {
  required DrawerView view,
  required String workspaceId,
  required Set<String> pinnedSet,
}) {
  var rows = sorted;
  final manual = view.sort == DrawerSort.manual ? view.manualOrder[workspaceId] : null;
  if (manual != null) {
    final rank = {for (var i = 0; i < manual.length; i++) manual[i]: i};
    final at = {for (var i = 0; i < sorted.length; i++) sorted[i].sessionId: i};
    rows = [...sorted]
      ..sort((a, b) {
        final ra = rank[a.sessionId] ?? -1;
        final rb = rank[b.sessionId] ?? -1;
        return ra != rb ? ra.compareTo(rb) : at[a.sessionId]!.compareTo(at[b.sessionId]!);
      });
  }
  return [
    for (final s in rows)
      if (pinnedSet.contains(s.sessionId)) s,
    for (final s in rows)
      if (!pinnedSet.contains(s.sessionId)) s,
  ];
}

/// Every workspace group in [blocks], nested ones included (preorder).
Iterable<WorkspaceBlock> drawerWorkspaceGroups(Iterable<DrawerBlock> blocks) sync* {
  for (final block in blocks) {
    if (block is WorkspaceBlock) {
      yield block;
      yield* drawerWorkspaceGroups(block.children);
    }
  }
}

/// What 全选 picks: every conversation on screen (members of a collapsed
/// folder or workspace group are not).
List<String> drawerSelectableIds(List<DrawerBlock> blocks) => [
  for (final block in blocks)
    ...switch (block) {
      FolderBlock(:final folder) when folder.collapsed => const <String>[],
      WorkspaceBlock(:final collapsed) when collapsed => const <String>[],
      // A nested group's own rows come after the groups under it.
      WorkspaceBlock(:final children, :final items) => [
        ...drawerSelectableIds(children),
        for (final s in items) s.sessionId,
      ],
      _ => [for (final s in block.items) s.sessionId],
    },
];

/// Clock for day grouping (tests override it).
final drawerClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// What the filters see of the live providers: a cached (read-only) list has
/// no pending or unread marks.
({Map<String, PendingKind> pending, Set<String> unread}) _watchDrawerMarks(WidgetRef ref, DrawerScope scope) => (
  pending: scope.readOnly ? const {} : ref.watch(pendingInteractionsProvider),
  unread: scope.readOnly ? const {} : ref.watch(unreadSessionIdsProvider),
);

/// [drawerBlocks] (单列表) or [drawerTreeBlocks] (按工作区 / 按工作区树, by
/// [DrawerView.layout]) over the live providers; null while the list loads.
List<DrawerBlock>? watchDrawerBlocks(WidgetRef ref, {DateTime? now}) {
  final scope = ref.watch(drawerScopeProvider);
  if (scope == null) return null;
  final saved = ref.watch(drawerViewProvider);
  final view = saved.copyWith(sort: ref.watch(effectiveDrawerSortProvider));
  final layout = ref.watch(drawerPresentationLayoutProvider);
  final marks = _watchDrawerMarks(ref, scope);
  if (layout != DrawerLayout.time) {
    final sections = ref.watch(workspaceSectionsProvider);
    final ready = ref.watch(workspacesProvider.select((s) => s.ready));
    return drawerTreeBlocks(
      sessions: scope.sessions,
      workspaces: [for (final section in sections) ...section.items],
      sectionStarts: {
        for (final section in sections)
          if (section.title != null && section.items.isNotEmpty) section.items.first.workspaceId: section.title!,
      },
      pinnedIds: ref.watch(workspacesProvider.select((s) => s.pinnedSessionIds)),
      view: view,
      filter: ref.watch(drawerFilterProvider),
      pending: marks.pending,
      unread: marks.unread,
      createdAt: view.sort == DrawerSort.created ? ref.watch(sessionCreatedProvider) : const {},
      now: now ?? ref.watch(drawerClockProvider)(),
      selectedWorkspaceId: ref.watch(selectedWorkspaceIdProvider),
      readOnly: scope.readOnly || !ready,
      scoped: scope.scoped,
      nested: layout == DrawerLayout.nested,
    );
  }
  return drawerBlocks(
    sessions: scope.sessions,
    pinnedIds: ref.watch(workspacesProvider.select((s) => s.pinnedSessionIds)),
    view: view,
    filter: ref.watch(drawerFilterProvider),
    pending: marks.pending,
    unread: marks.unread,
    createdAt: view.sort == DrawerSort.created ? ref.watch(sessionCreatedProvider) : const {},
    now: now ?? ref.watch(drawerClockProvider)(),
    scoped: scope.scoped,
  );
}

/// [drawerFilterCounts] over the same providers as [watchDrawerBlocks];
/// null while the list loads.
Map<DrawerFilter, int>? watchDrawerFilterCounts(WidgetRef ref) {
  final scope = ref.watch(drawerScopeProvider);
  if (scope == null) return null;
  final marks = _watchDrawerMarks(ref, scope);
  return drawerFilterCounts(sessions: scope.sessions, pending: marks.pending, unread: marks.unread);
}

/// Each workspace group's rows as the list shows them now (any layout), for
/// 手动排序 to start from ([DrawerViewController.setSort]).
Map<String, List<String>> drawerGroupOrders(T Function<T>(ProviderListenable<T> provider) read) {
  final scope = read(drawerScopeProvider);
  if (scope == null) return const {};
  final view = read(drawerViewProvider);
  final blocks = drawerTreeBlocks(
    sessions: scope.sessions,
    workspaces: [for (final section in read(workspaceSectionsProvider)) ...section.items],
    pinnedIds: read(workspacesProvider).pinnedSessionIds,
    view: view,
    filter: DrawerFilter.all,
    pending: const {},
    unread: const {},
    createdAt: view.sort == DrawerSort.created ? read(sessionCreatedProvider) : const {},
    now: read(drawerClockProvider)(),
  );
  return {
    for (final g in drawerWorkspaceGroups(blocks)) g.workspace.workspaceId: [for (final s in g.items) s.sessionId],
  };
}
