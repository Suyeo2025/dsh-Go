// Browser-safe protocol, validation, and exact Remote descriptors. No Host or Node imports.
export const LIMITS = Object.freeze({
  folders: 200,
  membersPerFolder: 20_000,
  totalMembers: 100_000,
  membersPerOperation: 10_000,
  operations: 64,
  importSources: 4096,
  deletedIds: 20_000,
  mutationReceipts: 512,
  requestBytes: 16 * 1024 * 1024,
});

export class FolderError extends Error {
  constructor(code, message, details = {}) {
    super(message);
    this.name = 'FolderError';
    this.code = `session-folders/${code}`;
    this.details = details;
  }
}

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
function memberIds(value, max = LIMITS.membersPerFolder) {
  return unique(list(value, max, 'sessionIds', value => id(value, 200, 'sessionId')), 'sessionIds');
}
function name(value) {
  text(value, 64, 'name');
  if (!value.trim() || /[\u0000-\u001f\u007f]/u.test(value)) invalid('name must be non-blank text');
  return value;
}
export function parseFolder(value) {
  object(value, ['id', 'name', 'tint', 'emoji', 'sessionIds'], 'folder');
  return {
    id: id(value.id), name: name(value.name),
    ...(has(value, 'tint') ? { tint: integer(value.tint, 7, 'tint') } : {}),
    ...(has(value, 'emoji') ? { emoji: text(value.emoji, 32, 'emoji') } : {}),
    sessionIds: memberIds(value.sessionIds),
  };
}
function before(value, required = false) {
  if (!has(value, 'beforeId')) {
    if (required) invalid('beforeId is required');
    return {};
  }
  return { beforeId: value.beforeId === null ? null : id(value.beforeId, 160, 'beforeId') };
}
function parseOperation(value) {
  if (!value || typeof value !== 'object') invalid('operation must be an object');
  switch (value.type) {
    case 'create':
    case 'restore':
      object(value, ['type', 'folder', 'beforeId'], 'operation');
      return { type: value.type, folder: parseFolder(value.folder), ...before(value) };
    case 'update': {
      object(value, ['type', 'folderId', 'name', 'tint', 'emoji'], 'operation');
      if (!['name', 'tint', 'emoji'].some(key => has(value, key))) invalid('update must name a field');
      return {
        type: 'update', folderId: id(value.folderId),
        ...(has(value, 'name') ? { name: name(value.name) } : {}),
        ...(has(value, 'tint') ? { tint: value.tint === null ? null : integer(value.tint, 7, 'tint') } : {}),
        ...(has(value, 'emoji') ? { emoji: value.emoji === null ? null : text(value.emoji, 32, 'emoji') } : {}),
      };
    }
    case 'delete':
      object(value, ['type', 'folderId'], 'operation');
      return { type: 'delete', folderId: id(value.folderId) };
    case 'assign':
      object(value, ['type', 'folderId', 'sessionIds'], 'operation');
      return {
        type: 'assign', folderId: value.folderId === null ? null : id(value.folderId),
        sessionIds: memberIds(value.sessionIds, LIMITS.membersPerOperation),
      };
    case 'reorder':
      object(value, ['type', 'folderId', 'beforeId'], 'operation');
      return { type: 'reorder', folderId: id(value.folderId), ...before(value, true) };
    case 'import': {
      object(value, ['type', 'sourceId', 'folders'], 'operation');
      const folders = list(value.folders, LIMITS.folders, 'folders', parseFolder);
      unique(folders.map(folder => folder.id), 'folder ids');
      return { type: 'import', sourceId: id(value.sourceId, 160, 'sourceId'), folders };
    }
    default: invalid('unknown operation');
  }
}

export function parseApplyRequest(value) {
  try {
    if (new TextEncoder().encode(JSON.stringify(value) ?? '').byteLength > LIMITS.requestBytes) invalid('request is too large');
  } catch (error) {
    if (error instanceof FolderError) throw error;
    invalid('request must be JSON');
  }
  object(value, ['serverId', 'baseRevision', 'mutationId', 'operations'], 'request');
  const operations = list(value.operations, LIMITS.operations, 'operations', parseOperation);
  if (operations.length === 0) invalid('operations must not be empty');
  return {
    serverId: id(value.serverId, 160, 'serverId'),
    baseRevision: integer(value.baseRevision, Number.MAX_SAFE_INTEGER, 'baseRevision'),
    mutationId: id(value.mutationId, 160, 'mutationId'), operations,
  };
}

export function parseSnapshot(value) {
  object(value, ['protocolVersion', 'serverId', 'revision', 'folders'], 'snapshot');
  if (value.protocolVersion !== 1) invalid('unsupported protocolVersion');
  const folders = list(value.folders, LIMITS.folders, 'folders', parseFolder);
  unique(folders.map(folder => folder.id), 'folder ids');
  const members = folders.flatMap(folder => folder.sessionIds);
  if (members.length > LIMITS.totalMembers) invalid('total membership limit exceeded');
  unique(members, 'folder memberships');
  return {
    protocolVersion: 1, serverId: id(value.serverId, 160, 'serverId'),
    revision: integer(value.revision, Number.MAX_SAFE_INTEGER, 'revision'), folders,
  };
}


const resultCodec = {
  mode: 'strict', typeSymbol: 'dsh-session-folders#Snapshot',
  create: () => ({ parse: parseSnapshot }),
};

// Client boundaries validate commands before transport. Host registration uses
// a JSON carrier codec and validates the same parser after owner admission, so
// business failures retain the session-folders/invalid code.
export const SESSION_FOLDERS_REMOTE = Object.freeze({
  package: 'dsh-session-folders',
  descriptors: ['get', 'apply', 'follow'].map(method => ({
    id: `dsh-session-folders#sessionFolders/${method}`,
    service: 'sessionFolderController', namespace: 'sessionFolders', method,
    invocation: { kind: 'direct' },
    parameters: method === 'apply'
      ? [{ name: 'request', wire: 'request', source: 'json', codec: {
        mode: 'strict', typeSymbol: 'dsh-session-folders#ApplyRequest',
        create: () => ({ parse: parseApplyRequest }),
      } }] : [],
    cancellation: { parameter: 'signal' },
    ...(method === 'follow' ? { mode: 'stream' } : {}),
    result: resultCodec,
  })),
});
