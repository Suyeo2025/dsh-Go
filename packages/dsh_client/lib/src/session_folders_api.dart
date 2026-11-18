/// Shared conversation organization, provided by the optional host plugin
/// `dsh-session-folders`. These are virtual folders, never filesystem paths.
library;

import 'dart:async';

import 'errors.dart';
import 'models.dart';
import 'mux.dart';
import 'session_api.dart';

/// A malformed authority response is not an empty folder inventory.
Never _invalid() => throw const DshProtocolException('Invalid session folder snapshot');

bool _safeId(Object? value, int max) =>
    value is String &&
    value.isNotEmpty &&
    value.runes.length <= max &&
    value != '.' &&
    value != '..' &&
    !RegExp(r'[/\\\x00-\x1f\x7f]').hasMatch(value);

bool _onlyKeys(Map<Object?, Object?> value, Set<String> allowed) =>
    value.keys.every((key) => key is String && allowed.contains(key));

class SharedSessionFolder {
  const SharedSessionFolder({required this.id, required this.name, this.tint, this.emoji, this.sessionIds = const []});

  factory SharedSessionFolder.fromJson(Object? value) {
    if (value is! Map) _invalid();
    final id = value['id'];
    final name = value['name'];
    final tint = value['tint'];
    final emoji = value['emoji'];
    final ids = value['sessionIds'];
    if (!_onlyKeys(value, const {'id', 'name', 'tint', 'emoji', 'sessionIds'}) ||
        !_safeId(id, 160) ||
        name is! String ||
        name.trim().isEmpty ||
        name.runes.length > 64 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(name) ||
        (value.containsKey('tint') && (tint is! int || tint < 0 || tint > 7)) ||
        (value.containsKey('emoji') && (emoji is! String || emoji.runes.length > 32)) ||
        ids is! List ||
        ids.length > 20000 ||
        ids.any((id) => !_safeId(id, 200)) ||
        ids.toSet().length != ids.length) {
      _invalid();
    }
    return SharedSessionFolder(
      id: id as String,
      name: name,
      tint: tint as int?,
      emoji: emoji as String?,
      sessionIds: List<String>.unmodifiable(ids.cast<String>()),
    );
  }

  final String id;
  final String name;
  final int? tint;
  final String? emoji;
  final List<String> sessionIds;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    if (tint != null) 'tint': tint,
    if (emoji != null) 'emoji': emoji,
    'sessionIds': sessionIds,
  };
}

class SessionFolderSnapshot {
  const SessionFolderSnapshot({
    this.protocolVersion = 1,
    required this.serverId,
    required this.revision,
    this.folders = const [],
  });

  factory SessionFolderSnapshot.fromJson(Object? value) {
    if (value is! Map) _invalid();
    final serverId = value['serverId'];
    final revision = value['revision'];
    final raw = value['folders'];
    if (!_onlyKeys(value, const {'protocolVersion', 'serverId', 'revision', 'folders'}) ||
        value['protocolVersion'] != 1 ||
        !_safeId(serverId, 160) ||
        revision is! int ||
        revision < 0 ||
        revision > 9007199254740991 ||
        raw is! List ||
        raw.length > 200) {
      _invalid();
    }
    final folders = raw.map(SharedSessionFolder.fromJson).toList(growable: false);
    final folderIds = <String>{};
    final members = <String>{};
    for (final folder in folders) {
      if (!folderIds.add(folder.id)) _invalid();
      for (final id in folder.sessionIds) {
        if (!members.add(id) || members.length > 100000) _invalid();
      }
    }
    return SessionFolderSnapshot(serverId: serverId as String, revision: revision, folders: List.unmodifiable(folders));
  }

  final int protocolVersion;
  final String serverId;
  final int revision;
  final List<SharedSessionFolder> folders;

  Map<String, Object?> toJson() => {
    'protocolVersion': protocolVersion,
    'serverId': serverId,
    'revision': revision,
    'folders': [for (final folder in folders) folder.toJson()],
  };
}

abstract final class SessionFolderErrors {
  static const conflict = 'session-folders/conflict';
  static const unavailable = 'session-folders/unavailable';
  static const invalid = 'session-folders/invalid';
  static const notFound = 'session-folders/not-found';
  static const forbidden = 'session-folders/forbidden';
  static const storageFailed = 'session-folders/storage-failed';

  /// An explicit unregistered Remote is evidence of an old host. Proxy 404,
  /// denial, timeout and corrupt JSON are not evidence of local-only support.
  static bool isUnsupported(Object error) =>
      error is DshRemoteException &&
      (error.code == 'gateway/unknown-endpoint' ||
          error.code == 'gateway/method-not-found' ||
          (error.code == 'gateway/invocation-unavailable' &&
              error.message.contains('no active Remote method exports this endpoint')));
}

extension SessionFoldersApi on DshClient {
  /// [abandoned]: completes when the caller no longer wants the answer (its
  /// owner was disposed or reconnected). The capability probe below is then
  /// not opened, or is cancelled instead of waiting out its timeout.
  Future<SessionFolderSnapshot> getSessionFolders({Future<void>? abandoned}) async {
    var gone = false;
    MuxStream? probe;
    unawaited(
      abandoned?.then((_) {
        gone = true;
        final open = probe;
        if (open != null) unawaited(open.cancel());
      }),
    );
    try {
      return SessionFolderSnapshot.fromJson(await rpc.call('sessionFolders/get'));
    } on DshHttpException catch (error) {
      if (error.statusCode != 404 || gone) rethrow;
      // An unclaimed HTTP route and a proxy mistake both look like 404.
      // Ask only the already authenticated generation for explicit Remote
      // evidence. A capability check must not start/reconnect a carrier or
      // follow a different generation while the original lease is retiring.
      if (mux.state != DshConnectionState.connected || mux.generation == null) rethrow;
      final opened = probe = mux.open('sessionFolders/follow', const {});
      try {
        return await opened.items.map(SessionFolderSnapshot.fromJson).timeout(const Duration(seconds: 10)).first;
      } finally {
        await opened.cancel();
      }
    }
  }

  /// Atomic, revision-checked explicit commands. Never sends a replacement of
  /// the client's entire folder list. Preserve [mutationId] and the original
  /// [baseRevision] when retrying an ambiguous transport failure.
  Future<SessionFolderSnapshot> applySessionFolderChanges({
    required String serverId,
    required int baseRevision,
    required String mutationId,
    required List<Map<String, Object?>> operations,
  }) async => SessionFolderSnapshot.fromJson(
    await rpc.call('sessionFolders/apply', {
      'request': {
        'serverId': serverId,
        'baseRevision': baseRevision,
        'mutationId': mutationId,
        'operations': operations,
      },
    }),
  );

  /// A fresh authoritative baseline is required after each mux generation.
  /// Lost carriers reopen; host denials and invalid data surface and terminate
  /// the watch instead of pretending an empty list or retrying indefinitely.
  Stream<SessionFolderSnapshot> watchSessionFolders() {
    late final StreamController<SessionFolderSnapshot> controller;
    var stopped = false;
    MuxStream? current;
    Future<void> run() async {
      while (!stopped) {
        try {
          await mux.ready();
          if (stopped) break;
          current = mux.open('sessionFolders/follow', const {});
          await for (final value in current!.items) {
            if (stopped) break;
            controller.add(SessionFolderSnapshot.fromJson(value));
          }
          // A follow ending without a carrier loss is not a live authority.
          if (!stopped) {
            controller.addError(const DshClosedException('session folders follow ended'));
          }
          break;
        } on DshCarrierLostException {
          continue;
        } on Object catch (error, stack) {
          if (!stopped) controller.addError(error, stack);
          break;
        }
      }
      if (!controller.isClosed) await controller.close();
    }

    controller = StreamController<SessionFolderSnapshot>(
      onListen: () => unawaited(run()),
      onCancel: () async {
        stopped = true;
        await current?.cancel();
      },
    );
    return controller.stream;
  }
}
