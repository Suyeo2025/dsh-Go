// Navigation depends on Host entities, not a particular Web sidebar release.
// Synthetic, anonymous wire examples: existing required fields plus future
// presentation hints. These are not claims about a future Host's semantics.
import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

import 'support/fake_dsh.dart';

Map<String, Object?> _ok(Object? value) => {'ok': true, 'value': value};

Map<String, Object?> _workspace(String id, String path, List<String> members) => {
  'workspaceId': id,
  'path': path,
  'title': 'Project', // Duplicate labels must not become identity.
  'sessionIds': members,
  'createdAt': '2026-01-01T00:00:00.000Z',
  'updatedAt': '2026-01-02T00:00:00.000Z',
  'futurePresentation': {'icon': 'new-web-icon', 'displayMode': 'future-mode'},
};

Map<String, Object?> _baseline() => {
  'type': 'baseline',
  'futureFrameMetadata': {'revisionHint': 42},
  'value': {
    // Deliberately child-before-parent: this is registry order, not a tree.
    // Neither row has parentId, children or a Web component/layout contract.
    'items': [
      _workspace('w-child', '/srv/project/service', ['s-child']),
      _workspace('w-root', '/srv/project', ['s-root']),
    ],
    'archivedSessionIds': ['s-archived'],
    'pinnedSessionIds': ['s-root'],
    'futureViewOptions': {'groupBy': 'not-an-app-layout-enum'},
  },
};

Map<String, Object?> _sessions() => {
  'items': [
    for (final (id, cwd) in [
      ('s-root', '/srv/project'),
      ('s-child', '/srv/project/service'),
      // A bare-cwd session inside the path tree is not an attached member.
      ('s-bare', '/srv/project/unregistered'),
    ])
      {
        'sessionId': id,
        'cwd': cwd,
        'updatedAt': 12345,
        'running': false,
        'blank': false,
        'agentAvailable': true,
        'projections': {
          'kind': 'cached',
          'asOfSeq': 0,
          'values': {'title': 'Conversation $id', 'futureBadge': 'new'},
        },
        'futurePresentation': {'icon': 'changed-web-icon'},
      },
  ],
  'futureCatalogMetadata': {'displayHint': 'a-different-web-sidebar'},
};

void _expectRegistryFacts(WorkspaceBaseline baseline) {
  expect(baseline.workspaces.map((w) => w.workspaceId), ['w-child', 'w-root']);
  expect(baseline.workspaces.map((w) => w.path), ['/srv/project/service', '/srv/project']);
  expect(baseline.workspaces.map((w) => w.title), ['Project', 'Project']);
  expect(baseline.workspaces[0].sessionIds, ['s-child']);
  // The path ancestor must not acquire a child Workspace's or bare cwd's rows.
  expect(baseline.workspaces[1].sessionIds, ['s-root']);
  expect(baseline.archivedSessionIds, ['s-archived']);
  expect(baseline.pinnedSessionIds, ['s-root']);
  expect(baseline.workspaces.last.updatedAt, DateTime.utc(2026, 1, 2));
}

void main() {
  test('additive Web presentation hints do not turn the Workspace baseline into a Host tree', () {
    final baseline = WorkspaceUpdate.fromJson(_baseline()) as WorkspaceBaseline;
    _expectRegistryFacts(baseline);

    final changed =
        WorkspaceUpdate.fromJson({
              'type': 'upsert',
              'workspace': _workspace('w-child', '/srv/project/service', ['s-child', 's-new']),
              'futureFrameMetadata': {'uiOnly': true},
            })
            as WorkspaceUpsert;
    expect(changed.workspace.workspaceId, 'w-child');
    expect(changed.workspace.sessionIds, ['s-child', 's-new']);
    // Nesting may be derived by an App view; parsing does not rewrite its input.
    _expectRegistryFacts(baseline);
  });

  test('a missing optional folder Remote does not gate core Session/Workspace reads or passive opening', () async {
    final host = await FakeDsh.start(); // Isolated loopback fixture, never DSH production.
    addTearDown(host.close);
    // No __DSH_BOOT__, plugin inventory or DOM is required by these core reads.
    host.indexHtml = '<main>The Web shell presentation has changed.</main>';
    host.handlers['session/list'] = (args) {
      expect(args, {'_request': <String, Object?>{}});
      return _ok(_sessions());
    };
    host.handlers['sessionFolders/get'] = (args) {
      expect(args, isEmpty);
      return {
        'ok': false,
        'error': {'code': 'gateway/unknown-endpoint', 'message': 'Optional extension is absent', 'details': {}},
      };
    };
    final opened = <String>[];
    host.onOpen = (socket, streamId, endpoint, payload) {
      opened.add(endpoint);
      if (endpoint == 'workspace/follow') {
        expect(payload['args'], isEmpty);
        socket.item(streamId, _baseline());
      } else if (endpoint == 'session/follow') {
        final request = (payload['args']! as Map)['request']! as Map;
        expect(request['address'], {'kind': 'session', 'sessionId': 's-root'});
        expect(request.containsKey('activate'), isFalse);
        socket.item(streamId, {
          'type': 'snapshot',
          'header': {'version': 4, 'id': 's-root', 'cwd': '/srv/project', 'createdAt': 0, 'isSeeded': false},
          'cursor': 0,
          'records': [],
          'hasMore': false,
          'projections': {
            'asOfSeq': 0,
            'values': {'title': 'Root conversation'},
          },
          'futurePresentation': {'sidebarGroupBy': 'new-mode'},
        });
      } else {
        fail('Core navigation unexpectedly required $endpoint');
      }
    };
    final client = await DshClient.connect(baseUri: host.baseUri, token: FakeDsh.token);
    addTearDown(client.close);
    final indexReads = host.requests.where((request) => request['path'] == '/').length;

    final before = await client.listSessions();
    _expectRegistryFacts(await client.watchWorkspaces().first.timeout(const Duration(seconds: 2)) as WorkspaceBaseline);
    expect(before.map((s) => s.sessionId), ['s-root', 's-child', 's-bare']);
    expect(before.first.title, 'Conversation s-root');
    expect(before.last.cwd, '/srv/project/unregistered');
    expect(before.first.raw['futurePresentation'], {'icon': 'changed-web-icon'});

    await expectLater(client.getSessionFolders(), throwsA(predicate(SessionFolderErrors.isUnsupported)));

    // Reuse the same client/generation: unsupported optional metadata is local
    // to that feature, not a failed core session list or Workspace registry.
    final after = await client.listSessions();
    _expectRegistryFacts(await client.watchWorkspaces().first.timeout(const Duration(seconds: 2)) as WorkspaceBaseline);
    expect(after.map((s) => s.sessionId), before.map((s) => s.sessionId));
    expect(client.mux.state, DshConnectionState.connected);
    final event = await client.watch('s-root').first.timeout(const Duration(seconds: 2));
    expect(event, isA<SessionSnapshotEvent>());
    expect((event as SessionSnapshotEvent).header.id, 's-root');
    expect(event.header.cwd, '/srv/project');
    expect(event.projections.title, 'Root conversation');
    expect(opened, ['workspace/follow', 'workspace/follow', 'session/follow']);
    expect(host.requests.where((request) => request['path'] == '/'), hasLength(indexReads));
    expect(host.rpcCalls.map((call) => call['method']), ['session/list', 'sessionFolders/get', 'session/list']);
  });
}
