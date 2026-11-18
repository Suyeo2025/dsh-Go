import test from 'node:test'
import assert from 'node:assert/strict'
import { ALL_FOLDERS, UNFILED, canSaveFolderDraft, createFolderClientStore, folderMetadataStamp, isOwnerBaseline, parseSnapshot, projectSessionRows } from '../src/client-state.mjs'
import { SESSION_FOLDERS_REMOTE } from '../src/remote.mjs'

const snapshot = (revision = 1, folders = []) => ({ protocolVersion: 1, serverId: 'host-a', revision, folders })
const folder = (id, sessionIds = [], name = id) => ({ id, name, sessionIds })
const ok = value => ({ ok: true, value })
const failure = (code, details = {}) => ({ ok: false, error: { code, message: code, details } })
const turn = () => new Promise(resolve => setImmediate(resolve))
function fixture(options = {}) {
  let follow, lost, fail, stopped = 0
  const requests = []
  const transport = {
    get: options.get ?? (async () => ok(snapshot())),
    apply: options.apply ?? (async request => { requests.push(request); return ok(snapshot(request.baseRevision + 1)) }),
    follow(signal, onValue, onLost, onError) {
      follow = onValue; lost = onLost; fail = onError
      return () => { stopped++ }
    },
  }
  const store = createFolderClientStore(transport, { randomId: () => 'mutation-1' })
  return { store, requests, push: value => follow(value), lost: () => lost(), fail: error => fail(error), stopped: () => stopped }
}
async function ready(f) {
  f.store.setConnection(1, true)
  await turn()
  f.push(snapshot())
}

test('snapshot preserves empty folders, duplicate display names and unresolved member ids', () => {
  const value = parseSnapshot(snapshot(0, [folder('a', ['missing'], 'same'), folder('b', [], 'same')]))
  assert.deepEqual(value.folders.map(item => item.name), ['same', 'same'])
  assert.deepEqual(value.folders[0].sessionIds, ['missing'])
  assert.ok(Object.isFrozen(value.folders[0].sessionIds))
})

test('malformed baseline is not normalized into empty success', () => {
  for (const value of [null, {}, snapshot(-1), snapshot(1, [folder('a', ['s']), folder('b', ['s'])]), snapshot(1, [{ ...folder('a'), tint: 8 }])]) {
    assert.throws(() => parseSnapshot(value), { code: 'session-folders/invalid' })
  }
})

test('remote contribution exposes exact wire args and no Host code', () => {
  const contribution = SESSION_FOLDERS_REMOTE
  assert.equal(contribution.package, 'dsh-session-folders')
  assert.deepEqual(contribution.descriptors.map(item => [item.namespace, item.method, item.parameters.map(p => p.wire)]), [
    ['sessionFolders', 'get', []], ['sessionFolders', 'apply', ['request']], ['sessionFolders', 'follow', []],
  ])
  assert.equal(contribution.descriptors[2].mode, 'stream')
})

test('metadata drafts reject remote rename/marker changes without rejecting membership or order updates', () => {
  const original = { ...folder('a', ['s1'], 'Operations'), emoji: '🔧', tint: 2 }
  const baseline = folderMetadataStamp(original)
  assert.equal(canSaveFolderDraft(baseline, { ...original, sessionIds: ['s2'] }), true)
  assert.equal(canSaveFolderDraft(baseline, { ...original, name: 'Remote name' }), false)
  assert.equal(canSaveFolderDraft(baseline, { ...original, emoji: '📚' }), false)
  assert.equal(canSaveFolderDraft(baseline, { ...original, tint: 3 }), false)
  assert.equal(canSaveFolderDraft(folderMetadataStamp({ ...original, name: 'Latest' }), { ...original, name: 'Latest' }), true)
})

test('owner visibility is never inferred from restricted global grants', () => {
  assert.equal(isOwnerBaseline({ type: 'baseline', owner: true }), true)
  assert.equal(isOwnerBaseline({ type: 'baseline', owner: false, grants: [{ resource: { kind: 'global' }, actions: ['sessionFolders/get'] }] }), false)
  assert.equal(isOwnerBaseline({ owner: true }), false)
  assert.equal(isOwnerBaseline(null), false)
})

test('get success makes owner UI visible but only follow baseline permits edits', async () => {
  const f = fixture()
  f.store.setConnection(1, true)
  await turn()
  assert.equal(f.store.getSnapshot().authorized, true)
  assert.equal(f.store.getSnapshot().writable, false)
  assert.equal(await f.store.mutate([{ type: 'delete', folderId: 'a' }]), false)
  f.push(snapshot())
  assert.equal(f.store.getSnapshot().writable, true)
  f.store.dispose()
})

test('restricted get never authorizes or exposes names', async () => {
  const f = fixture({ get: async () => failure('session-folders/forbidden') })
  f.store.setConnection(1, true)
  await turn()
  assert.equal(f.store.getSnapshot().authorized, false)
  assert.equal(f.store.getSnapshot().snapshot, null)
  f.store.dispose()
})

test('mutation is narrow, revisioned, non-optimistic and has a stable gesture id', async () => {
  let release
  const requests = []
  const f = fixture({ apply: request => { requests.push(request); return new Promise(resolve => { release = resolve }) } })
  await ready(f)
  const operations = [{ type: 'assign', sessionIds: ['s'], folderId: 'a' }]
  const write = f.store.mutate(operations)
  assert.deepEqual(requests[0], { serverId: 'host-a', baseRevision: 1, mutationId: 'mutation-1', operations })
  assert.equal(f.store.getSnapshot().snapshot.revision, 1)
  assert.equal(await f.store.mutate(operations), false)
  release(ok(snapshot(2, [folder('a', ['s'])])))
  assert.equal(await write, true)
  assert.equal(f.store.getSnapshot().snapshot.revision, 2)
  f.store.dispose()
})

test('a later stream update wins over a delayed unary echo', async () => {
  let release
  const f = fixture({ apply: () => new Promise(resolve => { release = resolve }) })
  await ready(f)
  const write = f.store.mutate([{ type: 'delete', folderId: 'a' }])
  f.push(snapshot(3, [folder('remote')]))
  release(ok(snapshot(2)))
  await write
  assert.equal(f.store.getSnapshot().snapshot.revision, 3)
  assert.equal(f.store.getSnapshot().snapshot.folders[0].id, 'remote')
  f.store.dispose()
})

test('conflict adopts authoritative snapshot, retains visible error and never replays', async () => {
  let calls = 0
  const f = fixture({ apply: async () => { calls++; return failure('session-folders/conflict', { snapshot: snapshot(4, [folder('remote')]) }) } })
  await ready(f)
  assert.equal(await f.store.mutate([{ type: 'delete', folderId: 'a' }]), false)
  assert.equal(calls, 1)
  assert.equal(f.store.getSnapshot().snapshot.revision, 4)
  assert.equal(f.store.getSnapshot().error.code, 'session-folders/conflict')
  f.push(snapshot(5))
  assert.equal(f.store.getSnapshot().error.code, 'session-folders/conflict')
  f.store.dispose()
})

test('disconnect blocks blind writes and clears old identity, late get is ignored', async () => {
  let release
  const f = fixture({ get: () => new Promise(resolve => { release = resolve }) })
  f.store.setConnection('a', true)
  f.store.setConnection(null, false)
  release(ok(snapshot(9, [folder('secret')])) )
  await turn()
  assert.equal(f.store.getSnapshot().snapshot, null)
  assert.equal(f.store.getSnapshot().authorized, false)
  assert.equal(await f.store.mutate([{ type: 'delete', folderId: 'a' }]), false)
  f.store.dispose()
})

test('host switch ignores old follow and late mutation completion', async () => {
  let release
  const f = fixture({ apply: () => new Promise(resolve => { release = resolve }) })
  await ready(f)
  const write = f.store.mutate([{ type: 'delete', folderId: 'a' }])
  f.store.setConnection('new-generation', true)
  await turn()
  release(ok(snapshot(99, [folder('old-response')])) )
  await write
  assert.equal(f.store.getSnapshot().snapshot.revision, 1)
  assert.equal(f.store.getSnapshot().writable, false)
  f.store.dispose()
})

test('carrier loss keeps display snapshot but disables writes until a fresh baseline', async () => {
  const f = fixture()
  await ready(f)
  f.lost()
  assert.equal(f.store.getSnapshot().snapshot.revision, 1)
  assert.equal(f.store.getSnapshot().writable, false)
  f.push(snapshot(2))
  assert.equal(f.store.getSnapshot().writable, true)
  f.store.dispose()
  assert.equal(f.stopped(), 1)
})

test('write/storage errors preserve data and disable further writes until reload', async () => {
  const f = fixture({ apply: async () => failure('session-folders/storage-failed') })
  await ready(f)
  await f.store.mutate([{ type: 'delete', folderId: 'a' }])
  assert.equal(f.store.getSnapshot().snapshot.revision, 1)
  assert.equal(f.store.getSnapshot().writable, false)
  assert.equal(f.store.getSnapshot().error.code, 'session-folders/storage-failed')
  f.store.dispose()
})

test('bad follow frames never erase a valid snapshot and pause writes', async () => {
  const f = fixture()
  await ready(f)
  f.push({ protocolVersion: 1, revision: 2, folders: [] })
  assert.equal(f.store.getSnapshot().snapshot.revision, 1)
  assert.equal(f.store.getSnapshot().writable, false)
  assert.equal(f.store.getSnapshot().error.code, 'session-folders/invalid')
  f.store.dispose()
})

test('changed Host identity cannot install data into the previous authority lease', async () => {
  const f = fixture()
  await ready(f)
  f.push({ ...snapshot(2), serverId: 'host-b' })
  assert.equal(f.store.getSnapshot().snapshot, null)
  assert.equal(f.store.getSnapshot().authorized, false)
  assert.equal(f.store.getSnapshot().error.code, 'session-folders/identity-changed')
  f.store.dispose()
})

test('forbidden follow removes all previously read folder data', async () => {
  const f = fixture()
  await ready(f)
  f.fail({ code: 'session-folders/forbidden' })
  assert.equal(f.store.getSnapshot().authorized, false)
  assert.equal(f.store.getSnapshot().snapshot, null)
  f.store.dispose()
})

test('projection filters one list, preserves missing members and never duplicates a session', () => {
  const catalog = { ids: ['s1', 's1', 's2', 'child', 'blank'], byId: { s1: { title: 'Alpha' }, s2: { title: 'Beta' }, child: { origin: 'subagent' }, blank: { blank: true } } }
  const data = parseSnapshot(snapshot(1, [folder('a', ['s1', 'missing'])]))
  assert.deepEqual(projectSessionRows(catalog, data, ALL_FOLDERS).map(row => row.id), ['s1', 's2'])
  assert.deepEqual(projectSessionRows(catalog, data, UNFILED).map(row => row.id), ['s2'])
  assert.deepEqual(projectSessionRows(catalog, data, 'a').map(row => [row.id, row.known]), [['s1', true], ['missing', false]])
  assert.equal(projectSessionRows(catalog, data, 'a', 'ALPHA').length, 1)
  assert.equal(projectSessionRows(catalog, data, 'deleted-folder').length, 0)
})
