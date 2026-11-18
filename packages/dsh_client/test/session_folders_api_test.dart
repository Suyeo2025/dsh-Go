import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

import 'support/fake_dsh.dart';

Map<String, Object?> snapshot([int revision = 0]) => {
  'protocolVersion': 1,
  'serverId': 'authority-1',
  'revision': revision,
  'folders': [
    {
      'id': 'folder-1',
      'name': 'whole运维',
      'tint': 2,
      'emoji': '🛠',
      'sessionIds': ['S'],
    },
  ],
};

void main() {
  final wireFixtures =
      jsonDecode(File('../../plugins/session-folders/test/fixtures/snapshots-v1.json').readAsStringSync()) as List;
  for (final fixture in wireFixtures.cast<Map<String, Object?>>()) {
    test('shared wire fixture: ${fixture['name']}', () {
      if (fixture['valid'] == true) {
        expect(SessionFolderSnapshot.fromJson(fixture['snapshot']).toJson(), fixture['snapshot']);
      } else {
        expect(() => SessionFolderSnapshot.fromJson(fixture['snapshot']), throwsA(isA<DshProtocolException>()));
      }
    });
  }

  group('strict shared metadata parsing', () {
    test('round trips empty folders and membership without a cwd', () {
      final raw = snapshot();
      (raw['folders'] as List).add({'id': 'empty', 'name': '空分类', 'sessionIds': []});
      final value = SessionFolderSnapshot.fromJson(raw);
      expect(value.serverId, 'authority-1');
      expect(value.folders.first.name, 'whole运维');
      expect(value.folders.last.sessionIds, isEmpty);
      expect(value.toJson(), raw);
      expect(value.folders.first.toJson().containsKey('cwd'), isFalse);
      expect(() => value.folders.clear(), throwsUnsupportedError);
      expect(() => value.folders.first.sessionIds.clear(), throwsUnsupportedError);
    });

    for (final bad in <Object?>[
      null,
      [],
      {},
      {...snapshot(), 'protocolVersion': 2},
      {...snapshot(), 'serverId': ''},
      {...snapshot(), 'revision': -1},
      {...snapshot(), 'revision': 0.5},
      {...snapshot(), 'folders': null},
      {
        ...snapshot(),
        'folders': ['bad'],
      },
      {
        ...snapshot(),
        'folders': [
          <String, Object?>{'id': 'x', 'name': ' ', 'sessionIds': []},
        ],
      },
      {
        ...snapshot(),
        'folders': [
          <String, Object?>{
            'id': 'x',
            'name': 'n',
            'sessionIds': ['S', 'S'],
          },
        ],
      },
      {
        ...snapshot(),
        'folders': [
          <String, Object?>{
            'id': 'x',
            'name': 'n',
            'sessionIds': ['../S'],
          },
        ],
      },
      {
        ...snapshot(),
        'folders': [
          <String, Object?>{'id': 'x', 'name': 'n', 'tint': 9, 'sessionIds': []},
        ],
      },
      {
        ...snapshot(),
        'folders': [
          {
            'id': 'a',
            'name': 'A',
            'sessionIds': ['S'],
          },
          {
            'id': 'b',
            'name': 'B',
            'sessionIds': ['S'],
          },
        ],
      },
      {
        ...snapshot(),
        'folders': [
          {'id': 'a', 'name': 'A', 'sessionIds': []},
          {'id': 'a', 'name': 'B', 'sessionIds': []},
        ],
      },
    ]) {
      test('rejects invalid authority data: $bad', () {
        expect(() => SessionFolderSnapshot.fromJson(bad), throwsA(isA<DshProtocolException>()));
      });
    }

    test('only explicit unsupported Remote codes allow local compatibility', () {
      expect(
        SessionFolderErrors.isUnsupported(const DshRemoteException('gateway/unknown-endpoint', 'missing')),
        isTrue,
      );
      expect(
        SessionFolderErrors.isUnsupported(const DshRemoteException('gateway/method-not-found', 'missing')),
        isTrue,
      );
      expect(
        SessionFolderErrors.isUnsupported(
          const DshRemoteException(
            'gateway/invocation-unavailable',
            'sessionFolders/follow: no active Remote method exports this endpoint',
          ),
        ),
        isTrue,
      );
      for (final error in [
        const DshRemoteException('gateway/invocation-unavailable', 'this peer cannot invoke this stream'),
        const DshRemoteException('gateway/definition-unavailable', 'strict definition withdrawn'),
        const DshRemoteException('gateway/service-unavailable', 'service not ready'),
        const DshHttpException(404, 'proxy route'),
        const DshHttpException(401, 'sign in'),
        const DshRemoteException(SessionFolderErrors.forbidden, 'denied'),
        const DshRemoteException(SessionFolderErrors.unavailable, 'failed storage'),
        const DshTransportException('offline'),
        const DshProtocolException('bad JSON'),
      ]) {
        expect(SessionFolderErrors.isUnsupported(error), isFalse);
      }
    });
  });

  group('RPC and mux transport', () {
    late FakeDsh host;
    setUp(() async => host = await FakeDsh.start());
    tearDown(() => host.close());

    Future<DshClient> connect() async {
      final client = await DshClient.connect(
        baseUri: host.baseUri,
        token: FakeDsh.token,
        muxOptions: const MuxOptions(readyTimeout: Duration(seconds: 2), retryCaps: [Duration(milliseconds: 20)]),
      );
      addTearDown(client.close);
      return client;
    }

    test('get uses no guessed local data and apply sends explicit commands', () async {
      host.handlers['sessionFolders/get'] = (args) {
        expect(args, isEmpty);
        return {'ok': true, 'value': snapshot()};
      };
      const operations = [
        {
          'type': 'assign',
          'sessionIds': ['S'],
          'folderId': null,
        },
      ];
      host.handlers['sessionFolders/apply'] = (args) {
        expect(args, {
          'request': {
            'serverId': 'authority-1',
            'baseRevision': 0,
            'mutationId': 'stable-request-id',
            'operations': operations,
          },
        });
        return {'ok': true, 'value': snapshot(1)};
      };
      final client = await connect();
      expect((await client.getSessionFolders()).folders.single.name, 'whole运维');
      final value = await client.applySessionFolderChanges(
        serverId: 'authority-1',
        baseRevision: 0,
        mutationId: 'stable-request-id',
        operations: operations,
      );
      expect(value.revision, 1);
    });

    test('conflict preserves authoritative details for a caller refresh', () async {
      host.handlers['sessionFolders/apply'] = (_) => {
        'ok': false,
        'error': {
          'code': SessionFolderErrors.conflict,
          'message': 'refresh before editing',
          'details': {'snapshot': snapshot(9)},
        },
      };
      final client = await connect();
      await expectLater(
        client.applySessionFolderChanges(
          serverId: 'authority-1',
          baseRevision: 0,
          mutationId: 'conflict',
          operations: const [],
        ),
        throwsA(
          isA<DshRemoteException>()
              .having((e) => e.code, 'code', SessionFolderErrors.conflict)
              .having((e) => (e.details['snapshot'] as Map)['revision'], 'revision', 9),
        ),
      );
    });

    test('an HTTP 404 probes the authenticated mux rather than guessing local-only', () async {
      // No unary handler: FakeDsh returns a carrier 404, just like an unclaimed host route.
      host.onOpen = (socket, streamId, endpoint, payload) {
        expect(endpoint, 'sessionFolders/follow');
        socket.send({
          'type': 'error',
          'streamId': streamId,
          'error': {
            'code': 'gateway/invocation-unavailable',
            'message': 'no active Remote method exports this endpoint',
          },
        });
      };
      final client = await connect();
      await expectLater(client.getSessionFolders(), throwsA(predicate(SessionFolderErrors.isUnsupported)));
      host.onOpen = (socket, streamId, endpoint, payload) => socket.item(streamId, snapshot(3));
      expect((await client.getSessionFolders()).revision, 3);
      host.onOpen = (socket, streamId, endpoint, payload) => socket.send({
        'type': 'error',
        'streamId': streamId,
        'error': {'code': SessionFolderErrors.forbidden, 'message': 'owner only'},
      });
      await expectLater(
        client.getSessionFolders(),
        throwsA(isA<DshRemoteException>().having(SessionFolderErrors.isUnsupported, 'isUnsupported', isFalse)),
      );
    });

    test('a capability probe never starts an unstarted carrier', () async {
      final client = await DshClient.connect(baseUri: host.baseUri, token: FakeDsh.token, startMux: false);
      addTearDown(client.close);
      var opened = 0;
      host.onOpen = (_, _, _, _) => opened++;
      await expectLater(
        client.getSessionFolders(),
        throwsA(isA<DshHttpException>().having((error) => error.statusCode, 'status', 404)),
      );
      expect(client.mux.generation, isNull);
      expect(opened, 0);
    });

    test('an abandoned capability probe is cancelled, or never opened', () async {
      final opens = <String>[];
      final opened = Completer<void>();
      host.onOpen = (socket, streamId, endpoint, payload) {
        opens.add(streamId); // never answers
        if (!opened.isCompleted) opened.complete();
      };
      final client = await connect();
      final abandon = Completer<void>();
      final pending = client.getSessionFolders(abandoned: abandon.future);
      await opened.future.timeout(const Duration(seconds: 2));
      abandon.complete();
      // Cancelled at once, not after the 10 s probe timeout.
      await expectLater(pending.timeout(const Duration(seconds: 2)), throwsA(isA<StateError>()));
      await expectLater(client.getSessionFolders(abandoned: Future.value()), throwsA(isA<DshHttpException>()));
      expect(opens, hasLength(1));
    });

    test('a capability probe ends at carrier loss instead of following another generation', () async {
      var opened = 0;
      host.onOpen = (socket, streamId, endpoint, payload) {
        opened++;
        unawaited(socket.ws.close());
      };
      final client = await connect();
      await expectLater(client.getSessionFolders(), throwsA(isA<DshCarrierLostException>()));
      await client.mux.ready();
      expect(opened, 1);
    });

    test('follows full snapshots and cancels the logical stream', () async {
      host.onOpen = (socket, streamId, endpoint, payload) {
        expect(endpoint, 'sessionFolders/follow');
        expect(payload, {'args': {}});
        socket.item(streamId, snapshot());
        socket.item(streamId, snapshot(1));
      };
      final client = await connect();
      final values = await client.watchSessionFolders().take(2).toList().timeout(const Duration(seconds: 3));
      expect(values.map((v) => v.revision), [0, 1]);
    });

    test('a lost carrier reopens with a new authority baseline', () async {
      host.onOpen = (socket, streamId, endpoint, payload) {
        if (endpoint != 'sessionFolders/follow') return;
        socket.item(streamId, snapshot(socket.generation - 1));
        if (socket.generation == 1) {
          scheduleMicrotask(() => unawaited(socket.ws.close()));
        }
      };
      final client = await connect();
      final values = await client.watchSessionFolders().take(2).toList().timeout(const Duration(seconds: 5));
      expect(values.map((v) => v.revision), [0, 1]);
    });

    test('a follow denial or invalid snapshot never becomes an empty inventory', () async {
      host.onOpen = (socket, streamId, endpoint, payload) {
        socket.send({
          'type': 'error',
          'streamId': streamId,
          'error': {'code': SessionFolderErrors.forbidden, 'message': 'owner only'},
        });
      };
      final client = await connect();
      await expectLater(client.watchSessionFolders().first, throwsA(isA<DshRemoteException>()));
      host.onOpen = (socket, streamId, endpoint, payload) => socket.item(streamId, {});
      await expectLater(client.watchSessionFolders().first, throwsA(isA<DshProtocolException>()));
    });
  });
}
