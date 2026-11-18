// Shared folder authority. Preferences are a backup/display cache, never a
// replacement document or an offline write queue. No session/cwd APIs here.
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum FolderSyncMode { checking, localUnchecked, local, shared, offline, unavailable, forbidden }

class FolderSyncFailure implements Exception {
  const FolderSyncFailure(this.code);
  final String code;
}

/// Injectable transport keeps migration and late-result rules independently
/// testable. The production adapter is the typed dsh_client API.
class FolderSyncRemote {
  const FolderSyncRemote({required this.get, required this.apply, required this.follow});
  factory FolderSyncRemote.client(DshClient client) => FolderSyncRemote(
    get: ({abandoned}) => client.getSessionFolders(abandoned: abandoned),
    apply: ({required serverId, required baseRevision, required mutationId, required operations}) =>
        client.applySessionFolderChanges(
          serverId: serverId,
          baseRevision: baseRevision,
          mutationId: mutationId,
          operations: operations,
        ),
    follow: client.watchSessionFolders,
  );
  /// [abandoned] completes once this connection's owner has moved on.
  final Future<SessionFolderSnapshot> Function({Future<void>? abandoned}) get;
  final Future<SessionFolderSnapshot> Function({
    required String serverId,
    required int baseRevision,
    required String mutationId,
    required List<Map<String, Object?>> operations,
  })
  apply;
  final Stream<SessionFolderSnapshot> Function() follow;
}

class SessionFolderSync {
  SessionFolderSync({required this.key, required this.onChanged});
  final String key;
  final void Function() onChanged;
  FolderSyncMode mode = FolderSyncMode.checking;
  SessionFolderSnapshot? snapshot;
  String? errorCode;
  List<Map<String, Object?>> legacyFolders = [];
  String? legacyRaw;
  SharedPreferences? _prefs;
  Map<String, Object?> _migration = {};
  FolderSyncRemote? _remote;
  bool Function()? _lease;
  String? _identity;
  int _epoch = 0;
  bool _disposed = false;
  bool _initialized = false;
  bool _hasProbed = false;
  bool _localConfirmed = false;
  bool _authorityChanged = false;
  final Set<String?> _deniedIdentities = {};
  StreamSubscription<SessionFolderSnapshot>? _subscription;
  // Completed by the next connect() or dispose(): ends this epoch's reads.
  Completer<void>? _retire;
  Future<void> _cacheWrite = Future.value();

  String get backupKey => '$key.backup.v1';
  String get migrationKey => '$key.migration.v1';
  bool get canWrite => local || mode == FolderSyncMode.shared;
  bool get local => mode == FolderSyncMode.local || mode == FolderSyncMode.localUnchecked;
  bool get initialized => _initialized;
  bool get hasMigrated => _migration['serverId'] is String;
  bool get hasSharedHistory => hasMigrated || _migration['sourceId'] != null;
  bool _current(int epoch) => !_disposed && epoch == _epoch && (_lease?.call() ?? false);
  void _notify() {
    if (!_disposed) onChanged();
  }

  static String newId() {
    final random = Random.secure();
    return List.generate(24, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  /// Must run before any normal drawer preference write. Keep the *raw* value,
  /// including unrecognised fields, rather than a lossy re-encoding.
  Future<void> initialize() async {
    final prefs = await SharedPreferences.getInstance();
    if (_disposed) return;
    _prefs = prefs;
    legacyRaw = prefs.getString(key);
    if (legacyRaw != null && !prefs.containsKey(backupKey)) {
      if (!await prefs.setString(backupKey, legacyRaw!)) throw const FolderSyncFailure('backup-failed');
    }
    if (_disposed) return;
    final stored = prefs.getString(migrationKey);
    if (stored != null) _migration = Map<String, Object?>.from(jsonDecode(stored) as Map);
    // Only the original local document is an import source. Shared snapshots
    // have their own key and are never read by this path.
    final raw = legacyRaw;
    if (raw != null) {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) throw const FolderSyncFailure('local-data-invalid');
      final folders = decoded['folders'];
      if (folders != null && folders is! List) throw const FolderSyncFailure('local-data-invalid');
      if (folders is List) {
        legacyFolders = [for (final f in folders) Map<String, Object?>.from(f as Map)];
      }
    }
    _initialized = true;
    if (!hasSharedHistory) mode = FolderSyncMode.localUnchecked;
  }

  /// Revokes old host/client/generation work synchronously, before any awaits.
  /// identity includes the owner's configured connection/credential epoch.
  Future<void> connect(
    FolderSyncRemote? remote, {
    required String? identity,
    required bool Function() isCurrent,
  }) async {
    final epoch = ++_epoch;
    _retire?.complete();
    final retire = _retire = Completer<void>();
    _authorityChanged = false;
    final old = _subscription;
    _subscription = null;
    if (old != null) unawaited(old.cancel());
    final changedOwner = _identity != identity;
    _identity = identity;
    _remote = remote;
    _lease = isCurrent;
    if (changedOwner) snapshot = null;
    mode = remote == null && !hasSharedHistory && (!_hasProbed || _localConfirmed)
        ? (_localConfirmed ? FolderSyncMode.local : FolderSyncMode.localUnchecked)
        : FolderSyncMode.checking;
    errorCode = null;
    _notify();
    if (!_current(epoch)) return;
    final prefs = _prefs;
    if (prefs == null || !_initialized) {
      _fail('local-data-invalid');
      return;
    }
    // Unknown identity is not proof that a previous owner's cache is ours.
    if (identity != null && snapshot == null && !_deniedIdentities.contains(identity)) {
      final cached = prefs.getString('$key.shared.$identity');
      if (cached != null) {
        try {
          snapshot = _decodeSnapshot(jsonDecode(cached));
        } catch (_) {
          /* Fetch a real baseline. */
        }
      }
    }
    if (remote == null) {
      if (_deniedIdentities.contains(identity)) {
        _fail('session-folders/forbidden');
        return;
      }
      if (!hasSharedHistory && snapshot == null && (!_hasProbed || _localConfirmed)) {
        // Before the first capability check this is still the original local
        // feature, explicitly not a claimed shared/offline editing mode.
        mode = _localConfirmed ? FolderSyncMode.local : FolderSyncMode.localUnchecked;
      } else {
        mode = snapshot == null ? FolderSyncMode.unavailable : FolderSyncMode.offline;
        errorCode = 'offline';
      }
      _notify();
      return;
    }
    _hasProbed = true;
    _localConfirmed = false;
    try {
      var baseline = await remote.get(abandoned: retire.future);
      if (!_current(epoch)) return;
      final migratedServer = _migration['serverId'];
      final previousServer = migratedServer ?? _migration['attemptServerId'];
      final changedServer = previousServer != null && previousServer != baseline.serverId;
      if (migratedServer == null && !changedServer) {
        // The receipt hashes the entire request. Persist it before sending and
        // retry it byte-for-byte even if get now returns a higher revision.
        final source = (_migration['sourceId'] ?? newId()) as String;
        final storedPending = _migration['pending'];
        final pending = storedPending is Map
            ? Map<String, Object?>.from(storedPending)
            : <String, Object?>{
                'serverId': baseline.serverId,
                'baseRevision': baseline.revision,
                'mutationId': newId(),
                'operations': [
                  {
                    'type': 'import',
                    'sourceId': source,
                    'folders': [for (final folder in legacyFolders) _importFolder(source, folder)],
                  },
                ],
              };
        _migration = {..._migration, 'sourceId': source, 'attemptServerId': baseline.serverId, 'pending': pending};
        if (!await prefs.setString(migrationKey, jsonEncode(_migration))) {
          throw const FolderSyncFailure('backup-failed');
        }
        if (!_current(epoch)) return;
        baseline = await remote.apply(
          serverId: pending['serverId'] as String,
          baseRevision: pending['baseRevision'] as int,
          mutationId: pending['mutationId'] as String,
          operations: [
            for (final operation in pending['operations'] as List) Map<String, Object?>.from(operation as Map),
          ],
        );
        if (!_current(epoch)) return;
        if (baseline.serverId != pending['serverId']) throw const FolderSyncFailure('identity-changed');
        final migrated = {..._migration, 'serverId': baseline.serverId}..remove('pending');
        if (!await prefs.setString(migrationKey, jsonEncode(migrated))) throw const FolderSyncFailure('backup-failed');
        if (!_current(epoch)) return;
        _migration = migrated;
      }
      _accept(baseline, epoch, allowServerChange: true);
      if (changedServer) {
        errorCode = 'identity-changed';
        _notify();
      }
      if (!_current(epoch)) return;
      _subscription = remote.follow().listen(
        (next) {
          if (_current(epoch)) _accept(next, epoch);
        },
        onError: (Object error) {
          if (_current(epoch)) _fail(_code(error));
        },
        onDone: () {
          if (_current(epoch) && mode == FolderSyncMode.shared) _fail('offline');
        },
      );
    } catch (error) {
      if (!_current(epoch)) return;
      final code = _code(error);
      if (!hasSharedHistory && snapshot == null && SessionFolderErrors.isUnsupported(error)) {
        _localConfirmed = true;
        mode = FolderSyncMode.local;
        errorCode = null;
        _notify();
      } else if (code == 'session-folders/conflict' && _migration['pending'] != null) {
        // A CAS conflict proves this import did not commit. Retire only that
        // request's mutation ID; keep sourceId forever. The next explicit retry
        // can create a new request at the refreshed revision, not replay a
        // whole cached document.
        final retryable = {..._migration}..remove('pending');
        if (!await prefs.setString(migrationKey, jsonEncode(retryable))) {
          if (_current(epoch)) _fail('backup-failed');
          return;
        }
        if (!_current(epoch)) return;
        _migration = retryable;
        try {
          final fresh = await remote.get(abandoned: retire.future);
          if (!_current(epoch)) return;
          _accept(fresh, epoch);
        } catch (_) {
          /* Preserve any good cache when refresh also fails. */
        }
        if (_current(epoch)) _fail(code);
      } else {
        _fail(code);
      }
    }
  }

  Future<void> apply(List<Map<String, Object?>> operations, {bool Function()? isCurrent}) async {
    final epoch = _epoch;
    final remote = _remote;
    final base = snapshot;
    if (mode != FolderSyncMode.shared || remote == null || base == null || !_current(epoch)) {
      throw const FolderSyncFailure('offline');
    }
    if (isCurrent != null && !isCurrent()) throw const FolderSyncFailure('retired');
    final mutationId = newId();
    try {
      final next = await remote.apply(
        serverId: base.serverId,
        baseRevision: base.revision,
        mutationId: mutationId,
        operations: operations,
      );
      if (!_current(epoch) || (isCurrent != null && !isCurrent())) throw const FolderSyncFailure('retired');
      _accept(next, epoch);
      if (_authorityChanged) throw const FolderSyncFailure('identity-changed');
    } catch (error) {
      if (!_current(epoch)) throw const FolderSyncFailure('retired');
      final code = _code(error);
      if (code == 'session-folders/conflict') {
        // Refresh, never replay a full old document (or clear on refresh error).
        try {
          final fresh = await remote.get(abandoned: _retire?.future);
          if (_current(epoch)) _accept(fresh, epoch);
        } catch (_) {
          if (_current(epoch)) _fail('offline');
        }
        if (_current(epoch)) {
          errorCode = code;
          _notify();
        }
      } else if (code == 'session-folders/forbidden' ||
          code == 'gateway/forbidden' ||
          code == 'remote-access/denied' ||
          error is DshTransportException ||
          error is DshCarrierLostException ||
          error is DshHttpException ||
          error is DshProtocolException ||
          error is DshClosedException ||
          error is TimeoutException ||
          SessionFolderErrors.isUnsupported(error)) {
        _fail(code);
      } else {
        errorCode = code;
        _notify();
      }
      throw FolderSyncFailure(code);
    }
  }

  void _accept(SessionFolderSnapshot next, int epoch, {bool allowServerChange = false}) {
    if (!_current(epoch) || _authorityChanged && !allowServerChange) return;
    final old = snapshot;
    if (!allowServerChange && old != null && old.serverId != next.serverId) {
      _authorityChanged = true;
      _fail('identity-changed');
      return;
    }
    if (old != null && old.serverId == next.serverId && old.revision > next.revision) return;
    snapshot = next;
    _deniedIdentities.remove(_identity);
    mode = FolderSyncMode.shared;
    errorCode = null;
    _notify();
    final identity = _identity;
    if (identity == null) return;
    final encoded = jsonEncode(_encodeSnapshot(next));
    // Serialize cache writes, so a slow old preference write cannot beat a
    // newer follow snapshot. Each queued write rechecks its owner lease.
    _cacheWrite = _cacheWrite
        .then((_) async {
          if (_current(epoch)) await _prefs!.setString('$key.shared.$identity', encoded);
        })
        .catchError((_) {});
  }

  void _fail(String code) {
    errorCode = code;
    if (code == 'session-folders/forbidden' || code == 'gateway/forbidden' || code == 'remote-access/denied') {
      mode = FolderSyncMode.forbidden;
      _deniedIdentities.add(_identity);
      snapshot = null; // Do not display a previous owner's folder names.
      final identity = _identity;
      if (identity != null) {
        _cacheWrite = _cacheWrite
            .then((_) async {
              await _prefs?.remove('$key.shared.$identity');
            })
            .catchError((_) {});
      }
    } else {
      mode = snapshot == null ? FolderSyncMode.unavailable : FolderSyncMode.offline;
    }
    _notify();
  }

  static String _code(Object error) => switch (error) {
    DshRemoteException(:final code) => code,
    DshHttpException(statusCode: 401 || 403) => 'session-folders/forbidden',
    FolderSyncFailure(:final code) => code,
    _ => 'offline',
  };

  static Map<String, Object?> _importFolder(String source, Map<String, Object?> folder) => {
    'id': 'i${sha256.convert(utf8.encode('$source:${folder['id']}'))}',
    'name': folder['name'],
    if (folder['tint'] != null) 'tint': folder['tint'],
    if (folder['emoji'] != null) 'emoji': folder['emoji'],
    'sessionIds': folder['sessions'] ?? const <String>[],
  };

  static Map<String, Object?> _encodeSnapshot(SessionFolderSnapshot value) => {
    'protocolVersion': value.protocolVersion,
    'serverId': value.serverId,
    'revision': value.revision,
    'folders': [
      for (final f in value.folders)
        {'id': f.id, 'name': f.name, 'tint': ?f.tint, 'emoji': ?f.emoji, 'sessionIds': f.sessionIds},
    ],
  };
  static SessionFolderSnapshot _decodeSnapshot(Object? value) => SessionFolderSnapshot.fromJson(value);

  void dispose() {
    _disposed = true;
    _epoch++;
    _retire?.complete();
    _retire = null;
    final sub = _subscription;
    if (sub != null) unawaited(sub.cancel());
  }
}
