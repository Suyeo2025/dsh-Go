import test from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { FolderError, LIMITS, SessionFolderStore, createInitialState, parseApplyRequest, validateStoredState } from '../src/store.mjs';
import { SESSION_FOLDERS_REMOTE } from '../src/remote.mjs';

function fixture(initial = createInitialState('test-server')) {
  let state = structuredClone(initial);
  let chain = Promise.resolve();
  let fail = false;
  let beforeCommit;
  let writes = 0;
  const listeners = new Set();
  const adapter = {
    read: () => state,
    update(fn) {
      const operation = chain.then(async () => {
        const next = fn(state);
        if (beforeCommit) await beforeCommit;
        if (fail) throw new Error('ENOSPC private/path');
        state = structuredClone(next);
        writes++;
        for (const listener of listeners) listener(state);
        return structuredClone(state);
      });
      chain = operation.catch(() => {});
      return operation;
    },
    subscribe(listener) { listeners.add(listener); return () => listeners.delete(listener); },
  };
  const store = new SessionFolderStore(adapter);
  return {
    store, raw: () => structuredClone(state), writes: () => writes,
    fail: value => { fail = value; }, block: promise => { beforeCommit = promise; },
    corrupt: value => { state = value; }, listeners,
    request(operations, extra = {}) {
      return { serverId: store.get().serverId, baseRevision: store.get().revision, mutationId: randomUUID(), operations, ...extra };
    },
    apply(operations, extra) { return store.apply(this.request(operations, extra)); },
  };
}
const folder = (id, sessionIds = [], extra = {}) => ({ id, name: id, sessionIds, ...extra });
const create = (id, sessionIds, extra) => ({ type: 'create', folder: folder(id, sessionIds, extra) });
const code = suffix => error => error instanceof FolderError && error.code === `session-folders/${suffix}`;

test('create, selective update, assign, reorder and delete are pure metadata', async () => {
  const f = fixture();
  await f.apply([create('a', ['s1', 's2'], { tint: 2, emoji: '🧰' }), create('b', ['s3'])]);
  assert.deepEqual(f.store.get().folders.map(item => item.id), ['b', 'a']);
  await f.apply([{ type: 'update', folderId: 'a', name: 'whole运维', tint: null, emoji: null }]);
  assert.deepEqual(f.store.get().folders[1], { id: 'a', name: 'whole运维', sessionIds: ['s1', 's2'] });
  await f.apply([{ type: 'assign', sessionIds: ['s2', 'unknown-cold-session'], folderId: 'b' }]);
  assert.deepEqual(f.store.get().folders[0].sessionIds, ['s2', 'unknown-cold-session', 's3']);
  assert.deepEqual(f.store.get().folders[1].sessionIds, ['s1']);
  await f.apply([{ type: 'reorder', folderId: 'a', beforeId: 'b' }]);
  assert.deepEqual(f.store.get().folders.map(item => item.id), ['a', 'b']);
  await f.apply([{ type: 'assign', sessionIds: ['s1'], folderId: null }, { type: 'delete', folderId: 'a' }]);
  assert.equal(f.store.get().folders.length, 1);
  assert.deepEqual(f.raw().deletedIds, ['a']);
  assert.equal('cwd' in f.raw(), false);
  assert.equal('workspace' in f.raw(), false);
  // No session/workspace/file callback exists in the store's adapter.
  assert.deepEqual(Object.keys(f.store.adapter).sort(), ['read', 'subscribe', 'update']);
});

test('beforeId omission prepends, null appends, self-reorder is no-op', async () => {
  const f = fixture();
  await f.apply([create('a'), { ...create('b'), beforeId: null }, create('c')]);
  assert.deepEqual(f.store.get().folders.map(item => item.id), ['c', 'a', 'b']);
  const revision = f.store.get().revision;
  await f.apply([{ type: 'reorder', folderId: 'a', beforeId: 'a' }]);
  assert.equal(f.store.get().revision, revision);
  await f.apply([{ type: 'reorder', folderId: 'c', beforeId: null }]);
  assert.deepEqual(f.store.get().folders.map(item => item.id), ['a', 'b', 'c']);
});

test('batch failure does not commit any earlier operation', async () => {
  const f = fixture();
  const before = f.raw();
  await assert.rejects(f.apply([create('a'), { type: 'update', folderId: 'missing', name: 'x' }]), code('not-found'));
  assert.deepEqual(f.raw(), before);
  assert.equal(f.writes(), 0);
  await assert.rejects(f.apply([{ ...create('a'), beforeId: 'missing' }]), code('not-found'));
  assert.deepEqual(f.raw(), before);
});

test('same-revision concurrent writers have exactly one winner and a fresh conflict snapshot', async () => {
  const f = fixture();
  const a = f.request([create('a')]);
  const b = f.request([create('b')]);
  const results = await Promise.allSettled([f.store.apply(a), f.store.apply(b)]);
  assert.equal(results.filter(item => item.status === 'fulfilled').length, 1);
  const failure = results.find(item => item.status === 'rejected').reason;
  assert.equal(failure.code, 'session-folders/conflict');
  assert.equal(failure.details.snapshot.revision, 1);
  assert.deepEqual(failure.details.snapshot, f.store.get());
  assert.equal(f.writes(), 1);
});

test('same mutation retries deduplicate before revision and survive a restart', async () => {
  const f = fixture();
  const request = f.request([create('a')]);
  const a = await f.store.apply(request);
  assert.deepEqual(await f.store.apply(request), a);
  assert.equal(f.writes(), 1);
  const restarted = fixture(f.raw());
  assert.deepEqual(await restarted.store.apply(request), a);
  assert.equal(restarted.writes(), 0);
  await assert.rejects(restarted.store.apply({ ...request, operations: [create('changed')] }), code('invalid'));
});

test('deduplicated old request returns current snapshot, not a stale rollback', async () => {
  const f = fixture();
  const request = f.request([create('a')]);
  await f.store.apply(request);
  await f.apply([{ type: 'update', folderId: 'a', name: 'new' }]);
  const revision = f.store.get().revision;
  assert.deepEqual(await f.store.apply(request), f.store.get());
  assert.equal(f.store.get().revision, revision);
});

test('bounded mutation receipts cannot replay an evicted stale operation', async () => {
  const f = fixture();
  const request = f.request([create('a')]);
  await f.store.apply(request);
  for (let i = 0; i < LIMITS.mutationReceipts; i++) {
    await f.apply([{ type: 'update', folderId: 'a', name: `a-${i}` }]);
  }
  assert.equal(f.raw().mutationReceipts.length, LIMITS.mutationReceipts);
  await assert.rejects(f.store.apply(request), code('conflict'));
  assert.equal(f.store.get().folders.length, 1);
});

test('wrong authority always conflicts without applying old-host commands', async () => {
  const f = fixture();
  await assert.rejects(f.apply([create('a')], { serverId: 'other-server' }), code('conflict'));
  assert.equal(f.writes(), 0);
});

test('import keeps empty folders, source order, duplicate names and existing memberships', async () => {
  const f = fixture();
  await f.apply([create('existing', ['s1'])]);
  await f.apply([{ type: 'import', sourceId: 'phone-source', folders: [
    folder('legacy-a', ['s1', 's2'], { name: 'whole运维', tint: 3 }),
    folder('legacy-b', ['s2', 's3'], { name: 'whole运维', emoji: '🧰' }),
    folder('empty'),
  ] }]);
  assert.deepEqual(f.store.get().folders.map(item => item.id), ['existing', 'legacy-a', 'legacy-b', 'empty']);
  assert.deepEqual(f.store.get().folders.map(item => item.sessionIds), [['s1'], ['s2'], ['s3'], []]);
  assert.equal(f.store.get().folders[1].name, f.store.get().folders[2].name);
  assert.deepEqual(f.raw().imports, ['phone-source']);
});

test('permanent import receipt prevents resurrection after deletion and restarts', async () => {
  const f = fixture();
  const importOp = { type: 'import', sourceId: 'phone-source', folders: [folder('legacy', ['s1'])] };
  const originalRequest = f.request([importOp]);
  await f.store.apply(originalRequest);
  await f.apply([{ type: 'delete', folderId: 'legacy' }]);
  const restarted = fixture(f.raw());
  const before = restarted.raw();
  await restarted.apply([importOp]);
  assert.deepEqual(restarted.raw(), before);
  assert.deepEqual(await restarted.store.apply(originalRequest), restarted.store.get());
  assert.deepEqual(restarted.store.get().folders, []);
  await assert.rejects(restarted.apply([create('legacy')]), code('invalid'));
  await assert.rejects(restarted.apply([{ ...importOp, sourceId: 'new-source' }]), code('invalid'));
});

test('restore is explicit and only restores currently unassigned members', async () => {
  const f = fixture();
  await f.apply([create('a', ['s1', 's2'])]);
  await f.apply([{ type: 'delete', folderId: 'a' }, create('b', ['s2'])]);
  await f.apply([{ type: 'restore', folder: folder('a', ['s1', 's2']) }]);
  assert.deepEqual(f.store.get().folders.map(item => item.sessionIds), [['s1'], ['s2']]);
  await assert.rejects(f.apply([{ type: 'restore', folder: folder('a') }]), code('invalid'));
});

test('import capacity refuses without evicting a permanent source receipt', async () => {
  const state = createInitialState('test-server');
  state.imports = Array.from({ length: LIMITS.importSources }, (_, i) => `source-${i}`);
  const f = fixture(state);
  await assert.rejects(f.apply([{ type: 'import', sourceId: 'overflow', folders: [] }]), code('invalid'));
  assert.deepEqual(f.raw(), state);
  assert.equal(f.raw().imports[0], 'source-0');
});

test('write failure leaves memory and subscribers unchanged; FIFO remains usable', async () => {
  const f = fixture();
  const controller = new AbortController();
  const stream = f.store.follow(controller.signal);
  const baseline = await stream.next();
  assert.equal(baseline.value.revision, 0);
  let delivered = false;
  const next = stream.next().then(value => { delivered = true; return value; });
  const request = f.request([create('a')]);
  f.fail(true);
  await assert.rejects(f.store.apply(request), code('storage-failed'));
  assert.equal(f.store.get().revision, 0);
  assert.equal(delivered, false);
  f.fail(false);
  await f.store.apply(request);
  assert.equal((await next).value.revision, 1);
  controller.abort();
  assert.equal((await stream.next()).done, true);
  assert.equal(f.store.followers.size, 0);
});

test('publication and reads do not advance before durable commit', async () => {
  const f = fixture();
  let release;
  const blocked = new Promise(resolve => { release = resolve; });
  f.block(blocked);
  const operation = f.apply([create('a')]);
  await Promise.resolve();
  assert.equal(f.store.get().revision, 0);
  release();
  assert.equal((await operation).revision, 1);
});

test('follow baselines are complete; slow followers coalesce and reconnect safely', async () => {
  const f = fixture();
  const controller = new AbortController();
  const stream = f.store.follow(controller.signal);
  assert.equal((await stream.next()).value.revision, 0);
  await f.apply([create('a')]);
  await f.apply([{ type: 'update', folderId: 'a', name: 'current' }]);
  assert.equal((await stream.next()).value.revision, 2);
  controller.abort();
  await stream.next();
  const reconnect = f.store.follow(new AbortController().signal);
  assert.deepEqual((await reconnect.next()).value, f.store.get());
  await reconnect.return();
  assert.equal(f.store.followers.size, 0);
});

test('closing a store terminates subscriptions and refuses further operations', async () => {
  const f = fixture();
  const stream = f.store.follow(new AbortController().signal);
  await stream.next();
  const waiting = stream.next();
  f.store.close();
  assert.equal((await waiting).done, true);
  assert.equal(f.listeners.size, 0);
  assert.throws(() => f.store.get(), code('unavailable'));
  await assert.rejects(f.store.apply({}), code('unavailable'));
});

test('malformed stored data never becomes empty successful state', () => {
  for (const value of [undefined, null, {}, { ...createInitialState(), imports: null },
    { ...createInitialState(), folders: [folder('a', ['s1']), folder('b', ['s1'])] },
    { ...createInitialState(), revision: -1 }, { ...createInitialState(), protocolVersion: 2 }]) {
    assert.throws(() => validateStoredState(value), code('unavailable'));
    const f = fixture();
    f.corrupt(value);
    assert.throws(() => f.store.get(), code('unavailable'));
    f.store.close();
  }
});

test('strict input shapes, id safety, Unicode limits and caps reject before writing', async () => {
  const f = fixture();
  const badOperations = [
    create('../escape'), create('a', ['../session']), create('a', ['s', 's']),
    create('a', [], { name: ' ' }), create('a', [], { name: '😀'.repeat(65) }),
    create('a', [], { tint: 8 }), create('a', [], { emoji: '😀'.repeat(33) }),
    { ...create('a'), cwd: '/must-not-be-accepted' },
    { type: 'update', folderId: 'a' }, { type: 'unknown' },
    { type: 'assign', sessionIds: ['s'] }, { type: 'reorder', folderId: 'a' },
    { type: 'import', sourceId: 'x', folders: [folder('a'), folder('a')] },
  ];
  for (const op of badOperations) await assert.rejects(f.apply([op]), code('invalid'));
  await assert.rejects(f.store.apply({ ...f.request([create('a')]), extra: true }), code('invalid'));
  const sparse = Array(1);
  assert.throws(() => parseApplyRequest(f.request(sparse)), code('invalid'));
  await f.apply([create('a', [], { name: '😀'.repeat(64) })]);
  assert.equal(f.store.get().folders[0].name, '😀'.repeat(64));
  assert.equal(f.writes(), 1);
});

test('client Remote descriptors exactly match fixed wire and contain no host dependencies', () => {
  assert.equal(SESSION_FOLDERS_REMOTE.package, 'dsh-session-folders');
  assert.deepEqual(SESSION_FOLDERS_REMOTE.descriptors.map(item => [item.namespace, item.method]),
    [['sessionFolders', 'get'], ['sessionFolders', 'apply'], ['sessionFolders', 'follow']]);
  assert.deepEqual(SESSION_FOLDERS_REMOTE.descriptors[1].parameters.map(item => item.wire), ['request']);
  assert.equal(SESSION_FOLDERS_REMOTE.descriptors[1].parameters[0].codec.mode, 'strict');
  assert.equal(SESSION_FOLDERS_REMOTE.descriptors[2].cancellation.parameter, 'signal');
  assert.equal(SESSION_FOLDERS_REMOTE.descriptors[2].mode, 'stream');
});
