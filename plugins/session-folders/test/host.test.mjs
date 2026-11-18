import test from 'node:test';
import assert from 'node:assert/strict';
import { createRequire, registerHooks } from 'node:module';
import { access, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { randomUUID } from 'node:crypto';

// Resolve the explicitly supplied installed runtime read-only. No npm install,
// credentials, production home, network listener, or production patch is used.
const runtime = process.env.DSH_TEST_RUNTIME_ROOT
  ?? '/usr/local/lib/nodejs/node-v24.18.0-linux-x64/lib/node_modules/@deepseek-ai/dsh';
const runtimeRequire = createRequire(join(runtime, 'package.json'));
registerHooks({
  resolve(specifier, context, nextResolve) {
    if ((specifier.startsWith('@deepseek-ai/') || specifier === 'zod')
        && context.parentURL?.includes('/plugins/session-folders/')) {
      return { url: pathToFileURL(runtimeRequire.resolve(specifier)).href, shortCircuit: true };
    }
    return nextResolve(specifier, context);
  },
});

const { Context } = await import('@deepseek-ai/cordis');
const { Storage } = await import('@deepseek-ai/dsh-storage');
const { JsonStorageBackend } = await import('@deepseek-ai/dsh-storage-json');
const { DomainFacility } = await import('@deepseek-ai/dsh-storage-domain');
const { TypertRegistry } = await import('@deepseek-ai/dsh-typert-registry');
const { RemoteAccessService } = await import('@deepseek-ai/dsh-api-remote-access');
const { TypertGatewayService } = await import('@deepseek-ai/dsh-api-gateway');
const { Peer } = await import('@deepseek-ai/dsh-client-connection');
const { apply, assertFolderOwner, folderDomainSpec } = await import('../src/host.ts');
const { createInitialState } = await import('../src/store.mjs');
const { SESSION_FOLDERS_REMOTE } = await import('../src/remote.mjs');
const clientImplementation = new URL('./lib/types/client/index.js',
  pathToFileURL(runtimeRequire.resolve('@deepseek-ai/dsh-api-gateway/package.json')));
const { apply: applyClientGateway } = await import(clientImplementation.href);

async function hostFixture(t, { root, beforeStart, brokenOpen = false } = {}) {
  const ownedRoot = root === undefined;
  root ??= await mkdtemp(join(tmpdir(), 'session-folders-test-'));
  const ctx = new Context();
  // These are the shipped service classes, not lookalike fixture APIs.
  const storage = new Storage(ctx);
  const backend = new JsonStorageBackend(root);
  storage.backend.register('json', backend);
  const facility = new DomainFacility(ctx, { backend: 'json' });
  ctx.provide('storageDomain', brokenOpen ? { open: async () => { throw new Error('private/path'); } } : facility);
  new TypertRegistry(ctx);
  new RemoteAccessService(ctx);
  const gateway = new TypertGatewayService(ctx, {
    websocketHeartbeatIntervalMs: 2000, streamInboxBytes: 262144, websocketCompression: 'none',
  });
  const owner = new Peer(ctx, { principal: { kind: 'owner' }, interactions: 'none' });
  const restricted = new Peer(ctx, { principal: { kind: 'test-restricted' }, interactions: 'none' });
  const invoke = (method, args = {}, peer = owner) => gateway.invoke({ namespace: 'sessionFolders', method, args, peer });
  if (beforeStart) await beforeStart({ ctx, root, facility });
  await apply(ctx);
  t.after(async () => {
    await owner.dispose();
    await restricted.dispose();
    await facility.closeAll();
    await backend.close();
    await ctx.fiber.dispose();
    if (ownedRoot) {
      const absolute = await realpath(root);
      assert.equal(absolute, resolve(root));
      assert.ok(absolute.startsWith(join(tmpdir(), 'session-folders-test-')));
      await rm(absolute, { recursive: true, force: true });
    }
  });
  return { ctx, root, facility, gateway, owner, restricted, invoke,
    async change(operations, extra = {}) {
      const snapshot = await invoke('get');
      return invoke('apply', { request: { serverId: snapshot.serverId, baseRevision: snapshot.revision,
        mutationId: randomUUID(), operations, ...extra } });
    },
  };
}
const create = (id, sessionIds = []) => ({ type: 'create', folder: { id, name: id, sessionIds } });
const code = value => error => error?.code === value;

test('real Cordis + Typert + storageDomain get/apply/follow persist only the dedicated metadata unit', async t => {
  const h = await hostFixture(t);
  const baseline = await h.invoke('get');
  assert.deepEqual(baseline, { protocolVersion: 1, serverId: baseline.serverId, revision: 0, folders: [] });
  assert.ok(baseline.serverId);
  const abort = new AbortController();
  const stream = await h.gateway.stream({ namespace: 'sessionFolders', method: 'follow', args: {}, peer: h.owner, signal: abort.signal });
  const iterator = stream[Symbol.asyncIterator]();
  assert.deepEqual((await iterator.next()).value, baseline);
  const changed = await h.change([create('whole运维', ['stored-or-cold-session'])]);
  assert.deepEqual((await iterator.next()).value, changed);
  const document = JSON.parse(await readFile(join(h.root, 'session_folders.json'), 'utf8'));
  assert.equal(document.unit.name, 'session_folders');
  assert.equal(document.tables.state.root.revision, 1);
  assert.deepEqual(document.tables.state.root.folders[0].sessionIds, ['stored-or-cold-session']);
  assert.equal(h.ctx.get('sessions'), undefined);
  assert.equal(h.ctx.get('workspaceRegistry'), undefined);
  abort.abort();
  await iterator.return();
});

test('strict exact wire arguments and owner-side input validation use stable failures', async t => {
  const h = await hostFixture(t);
  await assert.rejects(h.invoke('get', { request: {} }), code('gateway/arguments-invalid'));
  await assert.rejects(h.invoke('apply', {}), code('session-folders/invalid'));
  await assert.rejects(h.invoke('apply', { request: {} }), code('session-folders/invalid'));
  await assert.rejects(h.change([{ ...create('a'), cwd: '/forbidden' }]), code('session-folders/invalid'));
  assert.equal((await h.invoke('get')).revision, 0);
});

test('all Remote methods deny restricted peers; even a mistakenly granted global policy cannot bypass owner checks', async t => {
  const h = await hostFixture(t);
  await h.change([create('private-folder', ['secret-member'])]);
  const params = { serverId: (await h.invoke('get')).serverId, baseRevision: 1, mutationId: randomUUID(), operations: [create('x')] };
  for (const [method, args] of [['get', {}], ['apply', { request: params }], ['follow', {}]]) {
    const operation = method === 'follow'
      ? h.gateway.stream({ namespace: 'sessionFolders', method, args, peer: h.restricted })
      : h.invoke(method, args, h.restricted);
    await assert.rejects(operation, error => {
      assert.equal(error.code, 'remote-access/denied');
      assert.equal(JSON.stringify(error).includes('private-folder'), false);
      assert.equal(JSON.stringify(error).includes('secret-member'), false);
      return true;
    });
  }
  h.ctx.remoteAccess.registerPolicy('test-restricted', {
    bindings: () => [{ resource: { kind: 'global' }, role: { name: 'mistaken-global-grant', resource: 'global', actions: ['sessionFolders/get', 'sessionFolders/apply', 'sessionFolders/follow'] } }],
  });
  for (const [method, args] of [['get', {}], ['apply', { request: params }], ['follow', {}]]) {
    const operation = method === 'follow'
      ? h.gateway.stream({ namespace: 'sessionFolders', method, args, peer: h.restricted })
      : h.invoke(method, args, h.restricted);
    await assert.rejects(operation, code('session-folders/forbidden'));
  }
  assert.equal((await h.invoke('get')).revision, 1);
  assert.throws(() => assertFolderOwner(undefined), code('session-folders/forbidden'));
});

test('invalid JSON and unsupported stored schema keep mounted endpoints unavailable without rewriting bytes', async t => {
  for (const contents of ['{not-json', JSON.stringify({ unit: { name: 'session_folders', version: 99 }, global: null, tables: {} })]) {
    await t.test(contents.startsWith('{not') ? 'malformed-medium' : 'version-mismatch', async t => {
      const h = await hostFixture(t, { beforeStart: async ({ root }) => {
        await writeFile(join(root, 'session_folders.json'), contents);
      } });
      await assert.rejects(h.invoke('get'), code('session-folders/unavailable'));
      await assert.rejects(h.change([create('x')]), code('session-folders/unavailable'));
      await assert.rejects(h.gateway.stream({ namespace: 'sessionFolders', method: 'follow', args: {}, peer: h.owner }), code('session-folders/unavailable'));
      assert.equal(await readFile(join(h.root, 'session_folders.json'), 'utf8'), contents);
    });
  }
});

test('semantically corrupted root record is not normalized into empty data', async t => {
  const state = createInitialState('host-test');
  state.folders = [{ id: 'keep-name', name: 'keep-name', sessionIds: ['s'] }, { id: 'bad', name: 'bad', sessionIds: ['s'] }];
  const contents = JSON.stringify({ unit: { name: 'session_folders', version: 1 }, global: null, tables: { state: { root: state } } });
  const h = await hostFixture(t, { beforeStart: async ({ root }) => writeFile(join(root, 'session_folders.json'), contents) });
  await assert.rejects(h.invoke('get'), code('session-folders/unavailable'));
  assert.equal(await readFile(join(h.root, 'session_folders.json'), 'utf8'), contents);
});

test('storage initialization failure is unavailable, never unsupported and never a successful empty baseline', async t => {
  const h = await hostFixture(t, { brokenOpen: true });
  await assert.rejects(h.invoke('get'), code('session-folders/unavailable'));
  assert.ok(h.ctx.typert.local.get('sessionFolders/get'));
  await assert.rejects(access(join(h.root, 'session_folders.json')));
});

test('shipped Gateway reports invocation-unavailable for an absent old-host namespace', async t => {
  const h = await hostFixture(t);
  const request = { namespace: 'missingSessionFolders', method: 'follow', args: {}, peer: h.owner };
  await assert.rejects(h.gateway.stream(request), code('gateway/invocation-unavailable'));
});

test('real domain FIFO rejects one concurrent stale write, with durable revision and conflict snapshot', async t => {
  const h = await hostFixture(t);
  const state = await h.invoke('get');
  const request = operations => ({ request: { serverId: state.serverId, baseRevision: state.revision, mutationId: randomUUID(), operations } });
  const results = await Promise.allSettled([h.invoke('apply', request([create('a')])), h.invoke('apply', request([create('b')]))]);
  assert.equal(results.filter(result => result.status === 'fulfilled').length, 1);
  const failure = results.find(result => result.status === 'rejected').reason;
  assert.equal(failure.code, 'session-folders/conflict');
  assert.deepEqual(failure.details.snapshot, await h.invoke('get'));
  const disk = JSON.parse(await readFile(join(h.root, 'session_folders.json'), 'utf8'));
  assert.equal(disk.tables.state.root.revision, 1);
});

test('real domain backend write refusal does not advance memory or a follow subscriber', async t => {
  const h = await hostFixture(t);
  const before = await h.invoke('get');
  const beforeBytes = await readFile(join(h.root, 'session_folders.json'), 'utf8');
  const domain = h.facility.get(folderDomainSpec.name);
  const originalPut = domain.unit.putRecord.bind(domain.unit);
  const abort = new AbortController();
  const stream = await h.gateway.stream({ namespace: 'sessionFolders', method: 'follow', args: {}, peer: h.owner, signal: abort.signal });
  const iterator = stream[Symbol.asyncIterator]();
  await iterator.next();
  let delivered = false;
  const next = iterator.next().then(value => { delivered = true; return value; });
  domain.unit.putRecord = async () => { throw new Error('ENOSPC private/path'); };
  const request = { serverId: before.serverId, baseRevision: before.revision, mutationId: randomUUID(), operations: [create('a')] };
  await assert.rejects(h.invoke('apply', { request }), code('session-folders/storage-failed'));
  assert.deepEqual(await h.invoke('get'), before);
  assert.equal(delivered, false);
  assert.equal(await readFile(join(h.root, 'session_folders.json'), 'utf8'), beforeBytes);
  domain.unit.putRecord = originalPut;
  const result = await h.invoke('apply', { request });
  assert.equal((await next).value.revision, result.revision);
  abort.abort();
  await iterator.return();
});

test('actual Client Remote $mount invokes exact shared descriptors including optional cancellation', async t => {
  const h = await hostFixture(t);
  const client = new Context();
  new TypertRegistry(client);
  client.provide('connection', {
    interactions: 'none',
    rpc: {
      async call(channel, endpoint, payload, signal) {
        assert.equal(channel, '/api');
        const [namespace, method] = endpoint.split('/');
        try { return { ok: true, value: await h.gateway.invoke({ namespace, method, args: payload.args, signal, peer: h.owner }) }; }
        catch (error) { return { ok: false, error: { code: error.code, message: error.message, details: error.details } }; }
      },
      async *open(channel, endpoint, payload, signal) {
        assert.equal(channel, '/api');
        const [namespace, method] = endpoint.split('/');
        yield* await h.gateway.stream({ namespace, method, args: payload.args, signal, peer: h.owner });
      },
    },
  });
  applyClientGateway(client);
  t.after(() => client.fiber.dispose());
  const unmount = await client.remote.$mount(SESSION_FOLDERS_REMOTE);
  const abort = new AbortController();
  const baseline = await client.remote.sessionFolders.get(abort.signal);
  assert.equal(baseline.ok, true);
  assert.deepEqual(baseline.value, await h.invoke('get'));
  const stream = client.remote.sessionFolders.follow(abort.signal);
  const iterator = stream[Symbol.asyncIterator]();
  assert.deepEqual((await iterator.next()).value, baseline.value);
  const updated = await client.remote.sessionFolders.apply({ serverId: baseline.value.serverId,
    baseRevision: baseline.value.revision, mutationId: randomUUID(), operations: [create('a')] }, abort.signal);
  assert.equal(updated.ok, true);
  assert.deepEqual((await iterator.next()).value, updated.value);
  const conflict = await client.remote.sessionFolders.apply({ serverId: baseline.value.serverId,
    baseRevision: 0, mutationId: randomUUID(), operations: [create('b')] });
  assert.equal(conflict.ok, false);
  assert.equal(conflict.error.code, 'session-folders/conflict');
  stream.dispose();
  await iterator.return();
  await unmount();
});

test('real store survives reopen with stable server identity, dedup and permanent import receipt', async t => {
  const root = await mkdtemp(join(tmpdir(), 'session-folders-test-'));
  t.after(async () => {
    const absolute = await realpath(root);
    assert.equal(absolute, resolve(root));
    assert.ok(absolute.startsWith(join(tmpdir(), 'session-folders-test-')));
    await rm(absolute, { recursive: true, force: true });
  });
  const h = await hostFixture(t, { root });
  const first = await h.invoke('get');
  const request = { serverId: first.serverId, baseRevision: 0, mutationId: randomUUID(), operations: [
    { type: 'import', sourceId: 'permanent-phone-source', folders: [{ id: 'legacy', name: 'whole运维', sessionIds: ['s1'] }] },
  ] };
  await h.invoke('apply', { request });
  await h.change([{ type: 'delete', folderId: 'legacy' }]);
  await h.facility.closeAll();
  const backend = new JsonStorageBackend(root);
  const ctx = new Context();
  new Storage(ctx).backend.register('json', backend);
  const facility = new DomainFacility(ctx, { backend: 'json' });
  const domain = await facility.open(folderDomainSpec);
  const record = domain.table('state').get('root');
  assert.equal(record.serverId, first.serverId);
  assert.deepEqual(record.imports, ['permanent-phone-source']);
  assert.deepEqual(record.folders, []);
  assert.equal(record.mutationReceipts[0].id, request.mutationId);
  await facility.closeAll();
  await backend.close();
  await ctx.fiber.dispose();
});
