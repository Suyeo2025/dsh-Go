import { createHash, randomUUID } from 'node:crypto';

import { LIMITS, FolderError, parseApplyRequest, parseFolder, parseSnapshot } from './remote.mjs';
export { LIMITS, FolderError, parseApplyRequest, parseFolder, parseSnapshot } from './remote.mjs';

function invalid(message) { throw new FolderError('invalid', message); }
function object(value, keys, label) {
  if (!value || typeof value !== 'object' || Array.isArray(value)
      || ![Object.prototype, null].includes(Object.getPrototypeOf(value))) invalid(`${label} must be an object`);
  if (Reflect.ownKeys(value).some(key => typeof key !== 'string' || !keys.includes(key))) invalid(`${label} has unknown fields`);
  return value;
}
function has(value, key) { return Object.hasOwn(value, key); }
function text(value, max, label) {
  if (typeof value !== 'string' || Array.from(value).length > max) invalid(`${label} is invalid`);
  return value;
}
function id(value, max = 160, label = 'id') {
  text(value, max, label);
  if (!value || value === '.' || value === '..' || /[\\/\u0000-\u001f\u007f]/u.test(value)) invalid(`${label} is invalid`);
  return value;
}
function integer(value, max, label) {
  if (!Number.isSafeInteger(value) || value < 0 || value > max) invalid(`${label} is invalid`);
  return value;
}
function list(value, max, label, parse) {
  if (!Array.isArray(value) || value.length > max || Object.keys(value).length !== value.length
      || Object.getOwnPropertySymbols(value).length) invalid(`${label} exceeds its limit or is not a plain array`);
  return value.map(parse);
}
function unique(values, label) {
  if (new Set(values).size !== values.length) invalid(`${label} contains duplicates`);
  return values;
}

export function createInitialState(serverId = randomUUID()) {
  return { ...parseSnapshot({ protocolVersion: 1, serverId, revision: 0, folders: [] }),
    imports: [], deletedIds: [], mutationReceipts: [] };
}

// Fail closed: authoritative records are never normalized by dropping entries.
export function validateStoredState(value) {
  try {
    object(value, ['protocolVersion', 'serverId', 'revision', 'folders', 'imports', 'deletedIds', 'mutationReceipts'], 'state');
    const snapshot = parseSnapshot({ protocolVersion: value.protocolVersion, serverId: value.serverId,
      revision: value.revision, folders: value.folders });
    const imports = unique(list(value.imports, LIMITS.importSources, 'imports', value => id(value)), 'imports');
    const deletedIds = unique(list(value.deletedIds, LIMITS.deletedIds, 'deletedIds', value => id(value)), 'deletedIds');
    const mutationReceipts = list(value.mutationReceipts, LIMITS.mutationReceipts, 'mutationReceipts', value => {
      object(value, ['id', 'hash'], 'mutation receipt');
      if (typeof value.hash !== 'string' || !/^[0-9a-f]{64}$/u.test(value.hash)) invalid('invalid receipt hash');
      return { id: id(value.id), hash: value.hash };
    });
    unique(mutationReceipts.map(item => item.id), 'receipt ids');
    return { ...snapshot, imports, deletedIds, mutationReceipts };
  } catch (error) {
    throw new FolderError('unavailable', 'The folder store is unavailable; existing data was not reset.');
  }
}

function snapshotOf(state) {
  return structuredClone({ protocolVersion: 1, serverId: state.serverId, revision: state.revision, folders: state.folders });
}
function findFolder(state, folderId) {
  const folder = state.folders.find(folder => folder.id === folderId);
  if (!folder) throw new FolderError('not-found', 'Folder not found.');
  return folder;
}
function insert(state, folder, beforeId, defaultFirst) {
  const at = beforeId === undefined ? (defaultFirst ? 0 : state.folders.length)
    : beforeId === null ? state.folders.length : state.folders.findIndex(item => item.id === beforeId);
  if (at < 0) throw new FolderError('not-found', 'The folder order anchor was not found.');
  state.folders.splice(at, 0, folder);
}
function unassigned(state, sessionIds) {
  const assigned = new Set(state.folders.flatMap(folder => folder.sessionIds));
  return sessionIds.filter(sid => !assigned.has(sid));
}
function assign(state, sessionIds, folderId) {
  const target = folderId === null ? null : findFolder(state, folderId);
  const moving = new Set(sessionIds);
  for (const folder of state.folders) folder.sessionIds = folder.sessionIds.filter(sid => !moving.has(sid));
  if (target) target.sessionIds = [...sessionIds, ...target.sessionIds];
}
function create(state, operation, restoring = false) {
  const folder = structuredClone(operation.folder);
  if (state.folders.some(item => item.id === folder.id)) invalid('Folder id already exists.');
  if (!restoring && state.deletedIds.includes(folder.id)) invalid('A deleted folder id requires explicit restore.');
  if (state.folders.length >= LIMITS.folders) invalid('Folder limit reached.');
  const members = restoring ? unassigned(state, folder.sessionIds) : folder.sessionIds;
  folder.sessionIds = [];
  insert(state, folder, operation.beforeId, true);
  assign(state, members, folder.id);
}
function applyOperation(state, operation) {
  switch (operation.type) {
    case 'create': create(state, operation); break;
    case 'restore': create(state, operation, true); break;
    case 'update': {
      const folder = findFolder(state, operation.folderId);
      for (const field of ['name', 'tint', 'emoji']) {
        if (!has(operation, field)) continue;
        if (operation[field] === null) delete folder[field];
        else folder[field] = operation[field];
      }
      break;
    }
    case 'delete': {
      findFolder(state, operation.folderId);
      if (!state.deletedIds.includes(operation.folderId)) {
        if (state.deletedIds.length >= LIMITS.deletedIds) invalid('Deleted id capacity reached; no records were removed.');
        state.deletedIds.push(operation.folderId);
      }
      state.folders = state.folders.filter(folder => folder.id !== operation.folderId);
      break;
    }
    case 'assign': assign(state, operation.sessionIds, operation.folderId); break;
    case 'reorder': {
      const folder = findFolder(state, operation.folderId);
      if (operation.beforeId === folder.id) break;
      state.folders = state.folders.filter(item => item.id !== folder.id);
      insert(state, folder, operation.beforeId, false);
      break;
    }
    case 'import': {
      if (state.imports.includes(operation.sourceId)) break;
      if (state.imports.length >= LIMITS.importSources) invalid('Import source capacity reached; no receipts were evicted.');
      // Import preserves both source order and all existing host folders. Earlier
      // imported folders win duplicate memberships; existing host assignments win.
      for (const folder of operation.folders) {
        if (state.deletedIds.includes(folder.id)) invalid('Import cannot restore a deleted folder id.');
        create(state, { folder, beforeId: null }, true);
      }
      state.imports.push(operation.sourceId);
      break;
    }
    default: invalid('unknown operation');
  }
}

const NO_WRITE = Symbol('session folders no write');

/** Adapter uses one storageDomain table record. update(fn) must run fn on its
 * durable FIFO chain, and subscribe(fn) emits only after durable publication. */
export class SessionFolderStore {
  constructor(adapter) {
    this.adapter = adapter;
    this.closed = false;
    this.followers = new Set();
    this.read();
    this.unsubscribe = adapter.subscribe(value => {
      let snapshot;
      let failure;
      try { snapshot = snapshotOf(validateStoredState(value)); }
      catch (error) { failure = error; }
      for (const follower of this.followers) follower(snapshot, failure);
    });
  }
  read() {
    if (this.closed) throw new FolderError('unavailable', 'The folder service is unavailable.');
    try { return validateStoredState(this.adapter.read()); }
    catch (error) {
      if (error instanceof FolderError) throw error;
      throw new FolderError('unavailable', 'The folder store is unavailable; existing data was not reset.');
    }
  }
  get() { return snapshotOf(this.read()); }
  async apply(rawRequest) {
    if (this.closed) throw new FolderError('unavailable', 'The folder service is unavailable.');
    const request = parseApplyRequest(rawRequest);
    const hash = createHash('sha256').update(JSON.stringify(request)).digest('hex');
    let noWriteSnapshot;
    try {
      const result = await this.adapter.update(current => {
        const state = validateStoredState(current);
        const receipt = state.mutationReceipts.find(item => item.id === request.mutationId);
        if (receipt) {
          if (receipt.hash !== hash) invalid('mutationId was already used for a different request.');
          noWriteSnapshot = snapshotOf(state);
          throw NO_WRITE;
        }
        if (request.serverId !== state.serverId || request.baseRevision !== state.revision) {
          throw new FolderError('conflict', 'Folder state changed. Refresh before trying again.', { snapshot: snapshotOf(state) });
        }
        const next = structuredClone(state);
        for (const operation of request.operations) applyOperation(next, operation);
        // Validate cross-folder uniqueness and aggregate limits before any write.
        parseSnapshot(snapshotOf(next));
        if (JSON.stringify([next.folders, next.imports, next.deletedIds])
            === JSON.stringify([state.folders, state.imports, state.deletedIds])) {
          noWriteSnapshot = snapshotOf(state);
          throw NO_WRITE;
        }
        if (state.revision === Number.MAX_SAFE_INTEGER) throw new FolderError('unavailable', 'Folder revision capacity reached.');
        next.revision++;
        next.mutationReceipts.push({ id: request.mutationId, hash });
        next.mutationReceipts = next.mutationReceipts.slice(-LIMITS.mutationReceipts);
        return next;
      });
      return snapshotOf(result);
    } catch (error) {
      if (error === NO_WRITE) return noWriteSnapshot;
      if (error instanceof FolderError) throw error;
      throw new FolderError('storage-failed', 'Folder changes could not be saved. Existing data was not replaced.');
    }
  }
  async *follow(signal) {
    if (!signal || typeof signal.addEventListener !== 'function') throw new FolderError('invalid', 'A cancellation signal is required.');
    signal.throwIfAborted();
    let latest;
    let failure;
    let wake;
    let lastRevision = -1;
    const notify = (snapshot, error) => {
      if (error) failure = error;
      else if (snapshot && snapshot.revision > lastRevision) latest = snapshot;
      wake?.();
    };
    const abort = () => wake?.();
    this.followers.add(notify);
    signal.addEventListener('abort', abort, { once: true });
    try {
      const baseline = this.get();
      lastRevision = baseline.revision;
      yield baseline;
      while (!signal.aborted) {
        if (failure) throw failure;
        if (this.closed) return;
        if (latest && latest.revision > lastRevision) {
          const snapshot = latest;
          latest = undefined;
          lastRevision = snapshot.revision;
          yield structuredClone(snapshot);
          continue;
        }
        await new Promise(resolve => {
          wake = resolve;
          if (signal.aborted || this.closed || failure || (latest && latest.revision > lastRevision)) resolve();
        });
        wake = undefined;
      }
    } finally {
      this.followers.delete(notify);
      signal.removeEventListener('abort', abort);
    }
  }
  close() {
    if (this.closed) return;
    this.closed = true;
    this.unsubscribe?.();
    for (const follower of this.followers) follower();
  }
}
