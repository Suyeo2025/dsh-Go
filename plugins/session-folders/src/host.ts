import type { Context } from '@deepseek-ai/cordis';
import { defineDomain, domainTable } from '@deepseek-ai/dsh-storage-domain';
import { RemoteError, TypertRemoteService } from '@deepseek-ai/dsh-typert-protocol';
import type { InvocationDescriptor, RemoteErrorCode, RemoteInvocation } from '@deepseek-ai/dsh-typert-protocol';
import type { TypertContribution } from '@deepseek-ai/dsh-typert-registry';
import { z } from 'zod';
import { FolderError, SessionFolderStore, createInitialState, validateStoredState } from './store.mjs';
import { SESSION_FOLDERS_REMOTE } from './remote.mjs';

export const name = 'session-folders';
export const inject = ['storageDomain', 'typert'];

// Explicitly registered by apply(), not exported through package ./typert.
// The Client contribution stays strict. The Host delays business parsing until
// after owner admission, rather than replacing domain errors with carrier errors.
export const TYPERT = {
  package: SESSION_FOLDERS_REMOTE.package,
  face: 'host',
  schemas: [],
  model: { services: [], events: [], objects: [] },
  invocations: SESSION_FOLDERS_REMOTE.descriptors.map(descriptor => ({
    ...descriptor,
    parameters: descriptor.parameters.map(parameter => ({ ...parameter, codec: { mode: 'src-json' } })),
  })) as unknown as InvocationDescriptor[],
} satisfies TypertContribution;

const stateSchema = z.custom<unknown>(value => {
  try { validateStoredState(value); return true; }
  catch { return false; }
}, { message: 'Invalid authoritative folder state; refusing to reset user data.' });

export const folderDomainSpec = defineDomain({
  name: 'session_folders',
  version: 1,
  layout: 'single',
  // Do not use backup-and-skip: a folder is user data, not a disposable cache.
  tables: { state: domainTable(stateSchema) },
});

export function assertFolderOwner(invocation: RemoteInvocation | undefined) {
  if (invocation?.peer.principal.kind !== 'owner') {
    throw new RemoteError('session-folders/forbidden' as RemoteErrorCode,
      'Only the Host owner may access conversation folders.', {} as never);
  }
}

function remoteFailure(error: unknown): never {
  if (error instanceof FolderError) {
    throw new RemoteError(error.code as RemoteErrorCode, error.message, error.details as never);
  }
  // Do not reveal filesystem paths, folder names, or members in an internal error.
  throw new RemoteError('session-folders/unavailable' as RemoteErrorCode,
    'Conversation folders are unavailable. Existing data has not been reset.', {} as never);
}

export class SessionFolderController extends TypertRemoteService {
  private store?: SessionFolderStore;

  constructor(ctx: Context, store?: SessionFolderStore) {
    super(ctx, 'sessionFolderController', { namespace: 'sessionFolders' });
    this.store = store;
  }

  // Local lifecycle seam only; absent from TYPERT, never remotely callable.
  attachStore(store: SessionFolderStore) { this.store = store; }

  private requireStore() {
    if (!this.store) throw new FolderError('unavailable',
      'Conversation folders are unavailable. Existing data has not been reset.');
    return this.store;
  }

  get(_signal?: AbortSignal) {
    assertFolderOwner(this.ctx.invocation);
    try { return this.requireStore().get(); }
    catch (error) { return remoteFailure(error); }
  }

  async apply(request: unknown, _signal?: AbortSignal) {
    assertFolderOwner(this.ctx.invocation);
    try { return await this.requireStore().apply(request); }
    catch (error) { return remoteFailure(error); }
  }

  follow(signal: AbortSignal) {
    assertFolderOwner(this.ctx.invocation);
    let store: SessionFolderStore;
    try { store = this.requireStore(); }
    catch (error) { return remoteFailure(error); }
    return (async function* () {
      try { yield* store.follow(signal); }
      catch (error) { remoteFailure(error); }
    })();
  }
}

/** Open no sessions and mutate no Workspace/cwd. Keep endpoints mounted even
 * when storage initialization fails, so Clients see unavailable, not an old
 * Host's unknown-endpoint fallback that could re-enable local authority. */
export async function apply(ctx: Context) {
  const controller = new SessionFolderController(ctx);
  ctx.typert.register(TYPERT);
  try {
    const domain = await ctx.storageDomain.open(folderDomainSpec);
    ctx.effect(() => () => domain.close(), 'session-folders: authoritative domain');
    const table = domain.table('state');
    if (table.get('root') === undefined) await table.put('root', createInitialState());
    // Synchronously validate before enabling reads or subscriptions.
    validateStoredState(table.get('root'));
    const store = new SessionFolderStore({
      read: () => table.get('root'),
      update: (transform: (current: unknown) => unknown) => table.update('root', transform),
      subscribe: (listener: (value: unknown) => void) => ctx.on('domain/changed', change => {
        if (change.domain === folderDomainSpec.name && change.table === 'state' && change.key === 'root') {
          listener(change.operation === 'put' ? change.value : undefined);
        }
      }),
    });
    ctx.effect(() => () => store.close(), 'session-folders: follow generations');
    controller.attachStore(store);
  } catch {
    // The controller intentionally remains unavailable. Never substitute empty
    // state for a malformed medium, permissions error, or unsupported version.
    ctx.logger.error('Conversation folder storage could not initialize; existing user data was not reset.');
  }
}
