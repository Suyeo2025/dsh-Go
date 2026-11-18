import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/state/drawer_view_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/read_list_identity.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dsh_app/state/session_folder_sync.dart';
import 'package:dsh_app/ui/shell/drawer/folder_sheets.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart';
import '../../../packages/dsh_client/test/support/fake_dsh.dart';

const _key = 'drawer.view.direct.test';
const _legacy =
    ' {"folders":[{"id":"old","name":"whole运维","tint":3,"emoji":"🛠","collapsed":true,"sessions":["s1","archived","not-in-current-list"]}],"sort":"created","unknown":{"keep":true}} ';
SessionFolderSnapshot _snapshot(
  int revision, {
  String server = 'server-A',
  List<SharedSessionFolder> folders = const [],
}) => SessionFolderSnapshot(serverId: server, revision: revision, folders: folders);
const _folder = SharedSessionFolder(id: 'shared', name: '电脑分类', sessionIds: ['s1', 'hidden']);

typedef _Call = ({String serverId, int baseRevision, String mutationId, List<Map<String, Object?>> operations});

class _Remote {
  SessionFolderSnapshot value = _snapshot(0);
  Object? getError;
  Object? applyError;
  Completer<SessionFolderSnapshot>? getReply;
  Completer<SessionFolderSnapshot>? applyReply;
  int gets = 0;
  final calls = <_Call>[];
  final events = StreamController<SessionFolderSnapshot>.broadcast(sync: true);
  FolderSyncRemote get transport => FolderSyncRemote(
    get: ({abandoned}) async {
      gets++;
      if (getError case final error?) throw error;
      return getReply?.future ?? value;
    },
    apply: ({required serverId, required baseRevision, required mutationId, required operations}) async {
      calls.add((serverId: serverId, baseRevision: baseRevision, mutationId: mutationId, operations: operations));
      if (applyError case final error?) throw error;
      return applyReply?.future ?? value;
    },
    follow: () => events.stream,
  );
  Future<void> close() => events.close();
}

Future<SessionFolderSync> _start({String key = _key}) async {
  final sync = SessionFolderSync(key: key, onChanged: () {});
  addTearDown(sync.dispose);
  await sync.initialize();
  return sync;
}

Future<void> _connect(SessionFolderSync sync, _Remote remote, {String? identity = 'owner-A', bool Function()? lease}) =>
    sync.connect(remote.transport, identity: identity, isCurrent: lease ?? () => true);
Future<void> _flush() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

class _RealHttp extends HttpOverrides {}

class _View extends DrawerViewController {
  _View(this.view);
  final DrawerView view;
  @override
  DrawerView build() => view;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({_key: _legacy}));

  test('backs up exact raw preferences before parsing, preserving unknown fields and every member', () async {
    final sync = await _start();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(sync.backupKey), _legacy);
    expect(prefs.getString(_key), _legacy);
    expect(sync.legacyFolders.single['sessions'], ['s1', 'archived', 'not-in-current-list']);
    expect(sync.legacyFolders.single['name'], 'whole运维');
    await prefs.setString(_key, '{broken');
    final broken = SessionFolderSync(key: _key, onChanged: () {});
    addTearDown(broken.dispose);
    await expectLater(broken.initialize(), throwsFormatException);
    expect(prefs.getString(sync.backupKey), _legacy);
  });

  test(
    'imports legacy once with stable source, derived folder ID and full membership; marks only after commit',
    () async {
      final sync = await _start();
      final remote = _Remote()..value = _snapshot(4, folders: [_folder]);
      addTearDown(remote.close);
      remote.applyReply = Completer();
      final pending = _connect(sync, remote);
      await _flush();
      final prefs = await SharedPreferences.getInstance();
      final before = jsonDecode(prefs.getString(sync.migrationKey)!) as Map;
      expect(before['serverId'], isNull);
      final request = remote.calls.single;
      expect(request.baseRevision, 4);
      expect(request.operations.single['type'], 'import');
      final imported = (request.operations.single['folders'] as List).single as Map;
      expect(imported['id'], isNot('old'));
      expect(imported['name'], 'whole运维');
      expect(imported['tint'], 3);
      expect(imported['emoji'], '🛠');
      expect(imported['sessionIds'], ['s1', 'archived', 'not-in-current-list']);
      expect(imported.containsKey('collapsed'), isFalse);
      remote.applyReply!.complete(_snapshot(5, folders: [_folder]));
      await pending;
      expect(sync.mode, FolderSyncMode.shared);
      expect(jsonDecode(prefs.getString(sync.migrationKey)!)['serverId'], 'server-A');
      expect(prefs.getString(_key), _legacy);
      expect(prefs.getString(sync.backupKey), _legacy);
    },
  );

  test('restart after Web deletion never imports the shared cache or legacy again', () async {
    final first = await _start();
    final remote = _Remote()..value = _snapshot(1, folders: [_folder]);
    addTearDown(remote.close);
    await _connect(first, remote);
    await _flush();
    first.dispose();
    final restarted = await _start();
    remote.calls.clear();
    remote.value = _snapshot(2); // Web deleted the folder.
    await _connect(restarted, remote);
    expect(remote.calls, isEmpty);
    expect(restarted.snapshot!.folders, isEmpty);
    expect(restarted.mode, FolderSyncMode.shared);
  });

  test('lost migration response retries the same sourceId, mutationId and folder IDs across restart', () async {
    final first = await _start();
    final remote = _Remote()..applyError = const DshTransportException('response lost');
    addTearDown(remote.close);
    await _connect(first, remote);
    final sent = remote.calls.single;
    expect(first.hasMigrated, isFalse);
    first.dispose();
    final second = await _start();
    remote.applyError = null;
    remote.value = _snapshot(1);
    await _connect(second, remote);
    final retried = remote.calls.last;
    expect(retried.baseRevision, sent.baseRevision);
    expect(retried.serverId, sent.serverId);
    expect(retried.mutationId, sent.mutationId);
    expect(retried.operations, sent.operations);
    expect(second.hasMigrated, isTrue);
  });

  test('a different server uses its baseline without importing old backup', () async {
    final sync = await _start();
    final remote = _Remote();
    addTearDown(remote.close);
    await _connect(sync, remote);
    remote.calls.clear();
    remote.value = _snapshot(0, server: 'server-B');
    await _connect(sync, remote);
    expect(remote.calls, isEmpty);
    expect(sync.snapshot!.serverId, 'server-B');
    expect(sync.errorCode, 'identity-changed');
    final prefs = await SharedPreferences.getInstance();
    expect(jsonDecode(prefs.getString(sync.migrationKey)!)['serverId'], 'server-A');
  });

  for (final error in <Object>[
    const DshRemoteException('gateway/unknown-endpoint', 'unknown'),
    const DshRemoteException('gateway/method-not-found', 'unknown'),
    const DshRemoteException('gateway/invocation-unavailable', 'no active Remote method exports this endpoint'),
  ]) {
    test('explicit unsupported dispatch allows never-migrated local compatibility: $error', () async {
      final sync = await _start();
      final remote = _Remote()..getError = error;
      addTearDown(remote.close);
      await _connect(sync, remote);
      expect(sync.mode, FolderSyncMode.local);
      expect(sync.canWrite, isTrue);
      expect(remote.calls, isEmpty);
    });
  }
  for (final error in <Object>[
    const DshHttpException(404, 'proxy wrong route'),
    const DshHttpException(401, 'unauthorized'),
    const DshRemoteException('session-folders/forbidden', 'restricted peer'),
    const DshRemoteException('gateway/invocation-unavailable', 'owner required'),
    const DshRemoteException('session-folders/storage-failed', 'corrupt disk'),
    const DshProtocolException('bad snapshot'),
    const DshTransportException('timeout'),
  ]) {
    test('no local downgrade on denial, timeout, proxy or corrupt authority: $error', () async {
      final sync = await _start();
      final remote = _Remote()..getError = error;
      addTearDown(remote.close);
      await _connect(sync, remote);
      expect(sync.local, isFalse);
      expect(sync.canWrite, isFalse);
      expect(remote.calls, isEmpty);
      expect((await SharedPreferences.getInstance()).getString(_key), _legacy);
    });
  }

  test('shared cache is owner scoped and offline read-only, never an import source', () async {
    final sync = await _start();
    final remote = _Remote()..value = _snapshot(1, folders: [_folder]);
    addTearDown(remote.close);
    await _connect(sync, remote);
    await _flush();
    final restarted = await _start();
    await restarted.connect(null, identity: 'owner-A', isCurrent: () => true);
    expect(restarted.snapshot!.folders.single.name, '电脑分类');
    expect(restarted.mode, FolderSyncMode.offline);
    await expectLater(
      restarted.apply([
        {'type': 'delete', 'folderId': 'shared'},
      ]),
      throwsA(isA<FolderSyncFailure>()),
    );
    await restarted.connect(null, identity: 'owner-B', isCurrent: () => true);
    expect(restarted.snapshot, isNull);
    expect(restarted.canWrite, isFalse);
    expect(remote.calls.length, 1);
  });

  test('once migrated, an unsupported endpoint never returns to local', () async {
    final sync = await _start();
    final remote = _Remote()..value = _snapshot(1, folders: [_folder]);
    addTearDown(remote.close);
    await _connect(sync, remote);
    remote.getError = const DshRemoteException('gateway/unknown-endpoint', 'unknown');
    await _connect(sync, remote);
    expect(sync.mode, FolderSyncMode.offline);
    expect(sync.snapshot!.folders.single.id, 'shared');
  });

  test('commands are not optimistic and concurrent conflict refreshes without whole-document replay', () async {
    final sync = await _start();
    final remote = _Remote()..value = _snapshot(5, folders: [_folder]);
    addTearDown(remote.close);
    await _connect(sync, remote);
    remote.calls.clear();
    remote.applyReply = Completer();
    final operations = <Map<String, Object?>>[
      {
        'type': 'assign',
        'sessionIds': ['s2'],
        'folderId': 'shared',
      },
    ];
    final mutation = sync.apply(operations);
    await _flush();
    expect(sync.snapshot!.revision, 5);
    expect(sync.snapshot!.folders.single.sessionIds, ['s1', 'hidden']);
    remote.value = _snapshot(
      6,
      folders: [
        const SharedSessionFolder(id: 'shared', name: 'Web改名', sessionIds: ['s1', 'hidden', 's3']),
      ],
    );
    remote.applyReply!.completeError(const DshRemoteException('session-folders/conflict', 'stale revision'));
    await expectLater(
      mutation,
      throwsA(isA<FolderSyncFailure>().having((e) => e.code, 'code', 'session-folders/conflict')),
    );
    expect(remote.calls.single.operations, operations);
    expect(remote.calls.single.baseRevision, 5);
    expect(sync.snapshot!.revision, 6);
    expect(sync.snapshot!.folders.single.sessionIds, ['s1', 'hidden', 's3']);
    expect(sync.errorCode, 'session-folders/conflict');
  });

  test('failed conflict refresh and disk-write failure never clear the last good snapshot', () async {
    final sync = await _start();
    final remote = _Remote()..value = _snapshot(5, folders: [_folder]);
    addTearDown(remote.close);
    await _connect(sync, remote);
    remote.applyError = const DshRemoteException('session-folders/storage-failed', 'disk failure');
    await expectLater(
      sync.apply([
        {'type': 'delete', 'folderId': 'shared'},
      ]),
      throwsA(isA<FolderSyncFailure>()),
    );
    expect(sync.snapshot!.folders.single.id, 'shared');
    remote.applyError = const DshRemoteException('session-folders/conflict', 'stale');
    remote.getError = const DshTransportException('offline');
    await expectLater(
      sync.apply([
        {'type': 'delete', 'folderId': 'shared'},
      ]),
      throwsA(isA<FolderSyncFailure>()),
    );
    expect(sync.snapshot!.folders.single.id, 'shared');
    expect(sync.mode, FolderSyncMode.offline);
  });

  test('forbidden follow hides cached names and remains forbidden when stream ends', () async {
    final sync = await _start();
    final remote = _Remote()..value = _snapshot(5, folders: [_folder]);
    await _connect(sync, remote);
    remote.events.addError(const DshRemoteException('session-folders/forbidden', 'owner required'));
    await remote.close();
    expect(sync.mode, FolderSyncMode.forbidden);
    expect(sync.snapshot, isNull);
    expect(sync.canWrite, isFalse);
  });

  test('host/client epoch revokes late get and cannot stamp migration metadata', () async {
    final sync = await _start();
    final first = _Remote()..getReply = Completer();
    final next = _Remote()..value = _snapshot(7, server: 'server-B');
    addTearDown(first.close);
    addTearDown(next.close);
    final old = _connect(sync, first);
    await _flush();
    await _connect(sync, next, identity: 'owner-B');
    first.getReply!.complete(_snapshot(0, server: 'server-A', folders: [_folder]));
    await old;
    expect(first.calls, isEmpty);
    expect(sync.snapshot!.serverId, 'server-B');
    final prefs = await SharedPreferences.getInstance();
    expect(jsonDecode(prefs.getString(sync.migrationKey)!)['serverId'], 'server-B');
  });

  test('generation lease revokes late apply and follow, including migration commit', () async {
    final sync = await _start();
    final remote = _Remote()..applyReply = Completer();
    addTearDown(remote.close);
    var generation = 1;
    final pending = _connect(sync, remote, lease: () => generation == 1);
    await _flush();
    generation = 2;
    remote.applyReply!.complete(_snapshot(4, folders: [_folder]));
    await pending;
    expect(sync.snapshot, isNull);
    expect(sync.hasMigrated, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(jsonDecode(prefs.getString(sync.migrationKey)!)['serverId'], isNull);
  });

  test('late mutation cannot replace another client baseline; decreasing follow revisions are ignored', () async {
    final sync = await _start();
    final remote = _Remote()..value = _snapshot(5, folders: [_folder]);
    final other = _Remote()..value = _snapshot(9);
    addTearDown(remote.close);
    addTearDown(other.close);
    await _connect(sync, remote);
    remote.applyReply = Completer();
    final pending = sync.apply([
      {'type': 'delete', 'folderId': 'shared'},
    ]);
    await _flush();
    await _connect(sync, other);
    remote.applyReply!.complete(_snapshot(6, folders: [_folder]));
    await expectLater(pending, throwsA(isA<FolderSyncFailure>().having((e) => e.code, 'code', 'retired')));
    remote.events.add(_snapshot(99, folders: [_folder]));
    other.events.add(_snapshot(8, folders: [_folder]));
    expect(sync.snapshot!.revision, 9);
    expect(sync.snapshot!.folders, isEmpty);
  });

  test('first offline legacy mode remains local, but a pending import can never downgrade', () async {
    final sync = await _start();
    await sync.connect(null, identity: null, isCurrent: () => true);
    expect(sync.mode, FolderSyncMode.localUnchecked);
    expect(sync.canWrite, isTrue);
    final remote = _Remote()..applyError = const DshTransportException('response lost');
    addTearDown(remote.close);
    await _connect(sync, remote);
    remote.getError = const DshRemoteException('gateway/unknown-endpoint', 'unknown');
    await _connect(sync, remote);
    expect(sync.canWrite, isFalse);
    await sync.connect(null, identity: 'owner-A', isCurrent: () => true);
    expect(sync.canWrite, isFalse);
  });

  test('strict receipt hash accepts a lost-response import at its ORIGINAL revision', () async {
    var value = _snapshot(0);
    String? original;
    SessionFolderSnapshot? receipt;
    var lost = false;
    final remote = FolderSyncRemote(
      get: ({abandoned}) async => value,
      follow: () => const Stream.empty(),
      apply: ({required serverId, required baseRevision, required mutationId, required operations}) async {
        final hashInput = jsonEncode({
          'serverId': serverId,
          'baseRevision': baseRevision,
          'mutationId': mutationId,
          'operations': operations,
        });
        if (original != null) {
          if (hashInput != original) throw const DshRemoteException('session-folders/invalid', 'mutation hash differs');
          return receipt!;
        }
        original = hashInput;
        value = _snapshot(1, folders: [_folder]);
        receipt = value;
        if (!lost) {
          lost = true;
          throw const DshTransportException('committed but response lost');
        }
        return value;
      },
    );
    final first = await _start();
    await first.connect(remote, identity: 'owner-A', isCurrent: () => true);
    expect(first.hasMigrated, isFalse);
    first.dispose();
    final restarted = await _start();
    await restarted.connect(remote, identity: 'owner-A', isCurrent: () => true);
    expect(restarted.hasMigrated, isTrue);
    expect(restarted.snapshot!.revision, 1);
  });

  test(
    'only explicit import conflict retires pending, preserves source, then creates a new request on retry',
    () async {
      final sync = await _start();
      final remote = _Remote()
        ..value = _snapshot(3)
        ..applyError = const DshRemoteException('session-folders/conflict', 'CAS');
      addTearDown(remote.close);
      await _connect(sync, remote);
      final first = remote.calls.single;
      expect(sync.errorCode, 'session-folders/conflict');
      expect(sync.canWrite, isFalse);
      expect(sync.snapshot!.revision, 3);
      remote.applyError = null;
      remote.value = _snapshot(4);
      await _connect(sync, remote);
      final second = remote.calls.last;
      expect(second.mutationId, isNot(first.mutationId));
      expect(second.baseRevision, 4);
      expect(second.operations, first.operations);
      expect(sync.hasMigrated, isTrue);
    },
  );

  test('a migration reply from a different authority never stamps the server marker', () async {
    final sync = await _start();
    final remote = _Remote()..applyReply = Completer();
    addTearDown(remote.close);
    final pending = _connect(sync, remote);
    await _flush();
    remote.applyReply!.complete(_snapshot(1, server: 'server-B'));
    await pending;
    expect(sync.hasMigrated, isFalse);
    expect(sync.canWrite, isFalse);
    expect(sync.errorCode, 'identity-changed');
    final prefs = await SharedPreferences.getInstance();
    expect(jsonDecode(prefs.getString(sync.migrationKey)!)['serverId'], isNull);
  });

  test('an ambiguous pending import is never sent to another server', () async {
    final sync = await _start();
    final remote = _Remote()..applyError = const DshTransportException('response lost');
    addTearDown(remote.close);
    await _connect(sync, remote);
    remote.calls.clear();
    remote.applyError = null;
    remote.value = _snapshot(0, server: 'server-B');
    await _connect(sync, remote);
    expect(remote.calls, isEmpty);
    expect(sync.snapshot!.serverId, 'server-B');
    expect(sync.errorCode, 'identity-changed');
    expect(sync.hasMigrated, isFalse);
  });

  test('authority changes inside follow lock writes until explicit get confirms', () async {
    final sync = await _start();
    final remote = _Remote()..value = _snapshot(1, folders: [_folder]);
    addTearDown(remote.close);
    await _connect(sync, remote);
    remote.events.add(_snapshot(2, server: 'server-B'));
    expect(sync.snapshot!.serverId, 'server-A');
    expect(sync.errorCode, 'identity-changed');
    expect(sync.canWrite, isFalse);
    remote.events.add(_snapshot(3));
    expect(sync.canWrite, isFalse);
    remote.value = _snapshot(2, server: 'server-B');
    await _connect(sync, remote);
    expect(sync.snapshot!.serverId, 'server-B');
  });

  test('remote-access/denied hides owner snapshot and evicts its offline cache', () async {
    final sync = await _start();
    final remote = _Remote()..value = _snapshot(1, folders: [_folder]);
    addTearDown(remote.close);
    await _connect(sync, remote);
    await _flush();
    remote.events.addError(const DshRemoteException('remote-access/denied', 'restricted peer'));
    expect(sync.mode, FolderSyncMode.forbidden);
    expect(sync.snapshot, isNull);
    await sync.connect(null, identity: 'owner-A', isCurrent: () => true);
    expect(sync.mode, FolderSyncMode.forbidden);
    expect(sync.snapshot, isNull);
    await _flush();
    expect((await SharedPreferences.getInstance()).getString('$_key.shared.owner-A'), isNull);
  });

  test('reading and editing legacy preferences never initializes a runtime/connection', () async {
    final key = DrawerViewController.keyFor(HostRef.local);
    SharedPreferences.setMockInitialValues({key: _legacy});
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final view = container.read(drawerViewProvider.notifier);
    await view.ready();
    expect(container.exists(activeConnectionProvider), isFalse);
    expect(container.read(drawerViewProvider).folders.single.name, 'whole运维');
    final id = await view.createFolder(List.filled(65, '😀').join());
    expect(container.read(drawerViewProvider).byId(id)!.name.runes.length, 64);
    expect(container.exists(activeConnectionProvider), isFalse);
    final old = container.read(drawerViewProvider).byId(id)!;
    await view.updateFolder(id!, name: 'new from Web');
    await expectLater(
      view.updateFolder(id, name: 'stale', expected: old),
      throwsA(isA<FolderSyncFailure>().having((e) => e.code, 'code', 'session-folders/conflict')),
    );
    expect(container.read(drawerViewProvider).byId(id)!.name, 'new from Web');
    expect((await SharedPreferences.getInstance()).getString('$key.backup.v1'), _legacy);
  });

  test(
    'real mux shared projection: local collapse sends no write; forgetMissing never clips shared members',
    () => HttpOverrides.runWithHttpOverrides(() async {
      final host = await FakeDsh.start();
      addTearDown(host.close);
      final connection = DshConnection(host.baseUri);
      await connection.login(FakeDsh.token);
      final client = DshClient.withCarrier(DshHttpCarrier(connection));
      addTearDown(client.close);
      await client.mux.ready();
      final value = _snapshot(4, folders: [_folder]);
      host.handlers['sessionFolders/get'] = (_) => {'ok': true, 'value': value.toJson()};
      host.handlers['sessionFolders/apply'] = (_) => {'ok': true, 'value': value.toJson()};
      final followed = Completer<void>();
      host.onOpen = (socket, id, endpoint, _) {
        if (endpoint == 'sessionFolders/follow') {
          socket.item(id, value.toJson());
          if (!followed.isCompleted) followed.complete();
        }
      };
      final key = DrawerViewController.keyFor(HostRef.local);
      SharedPreferences.setMockInitialValues({key: _legacy});
      final container = ProviderContainer(
        overrides: [
          activeConnectionProvider.overrideWithValue(AsyncData(HostConnection(client: client, isLocal: true))),
          readListIdentityProvider.overrideWithValue(ReadListIdentity.of(['test-owner'])),
        ],
      );
      addTearDown(container.dispose);
      container.read(activeConnectionProvider); // Normal UI owns connection start.
      final view = container.read(drawerViewProvider.notifier);
      await view.ready();
      await followed.future;
      final writes = host.rpcCalls.where((c) => c['method'] == 'sessionFolders/apply').length;
      expect(container.read(drawerViewProvider).folderSyncMode, FolderSyncMode.shared);
      await view.setCollapsed('shared', true);
      await view.forgetMissing({'s1'});
      expect(container.read(drawerViewProvider).byId('shared')!.sessionIds, ['s1', 'hidden']);
      expect(container.read(drawerViewProvider).byId('shared')!.collapsed, isTrue);
      expect(host.rpcCalls.where((c) => c['method'] == 'sessionFolders/apply').length, writes);
      expect(host.rpcCalls.where((c) => (c['method']! as String).startsWith('session/')), isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect((jsonDecode(prefs.getString(key)!)['folders'] as List).single['name'], 'whole运维');
      expect(prefs.getString('$key.backup.v1'), _legacy);
    }, _RealHttp()),
  );

  testWidgets('editor keeps draft on conflict and preserves tint behind emoji', (tester) async {
    usePhoneSurface(tester);
    FolderDraft? sent;
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        home: Scaffold(
          body: FolderEditorSheet(
            initial: const DrawerFolder(id: 'f', name: 'original', tint: 3, emoji: '🛠'),
            onSave: (draft) async {
              sent = draft;
              throw const FolderSyncFailure('session-folders/conflict');
            },
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'my draft');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(sent!.tint, 3);
    expect(sent!.emoji, '🛠');
    expect(find.text('my draft'), findsOneWidget);
    expect(find.textContaining('其他设备修改了对话分类'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('read-only and conflict status use existing sheet, localize and disable new folder', (tester) async {
    usePhoneSurface(tester);
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        home: const Scaffold(body: DrawerViewSheet()),
        overrides: [
          drawerViewProvider.overrideWith(
            () => _View(
              const DrawerView(
                loaded: true,
                folderSyncMode: FolderSyncMode.offline,
                folderSyncError: 'session-folders/conflict',
              ),
            ),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('其他设备修改了对话分类'), findsOneWidget);
    expect(find.text('重试同步'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
