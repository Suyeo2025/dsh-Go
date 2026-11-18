// Browser-safe state only. No Host, filesystem, React, or browser globals.
import { parseSnapshot as parseWireSnapshot } from './remote.mjs'
// A slash cannot appear in a real folder id; navigation keys cannot collide.
export const ALL_FOLDERS = '/all'
export const UNFILED = '/unfiled'

export const isOwnerBaseline = frame => frame?.type === 'baseline' && frame.owner === true

/** Membership/order changes do not invalidate an in-progress metadata draft. */
export function folderMetadataStamp(folder) {
  return JSON.stringify([folder.name, folder.emoji || null, folder.tint ?? null])
}

export const canSaveFolderDraft = (baselineStamp, folder) => baselineStamp === folderMetadataStamp(folder)

const invalid = () => Object.assign(new Error('Invalid session folder snapshot'), { code: 'session-folders/invalid' })

/** Validate with the shared protocol, then freeze without pruning unknown ids. */
export function parseSnapshot(value) {
  const parsed = parseWireSnapshot(value)
  const folders = parsed.folders.map(folder => Object.freeze({ ...folder, sessionIds: Object.freeze(folder.sessionIds) }))
  return Object.freeze({ ...parsed, folders: Object.freeze(folders) })
}

export function folderOf(snapshot, sessionId) {
  return snapshot?.folders.find(folder => folder.sessionIds.includes(sessionId))?.id ?? null
}

/** Exactly one row per id. Missing catalog entries remain visible only in their explicit folder. */
export function projectSessionRows(catalog, snapshot, filter = ALL_FOLDERS, query = '') {
  const ids = [...new Set(catalog?.ids ?? [])]
  const byId = catalog?.byId ?? {}
  const folder = snapshot?.folders.find(item => item.id === filter)
  const membership = new Map()
  for (const item of snapshot?.folders ?? []) for (const id of item.sessionIds) membership.set(id, item.id)
  const source = folder ? folder.sessionIds : ids
  const needle = query.trim().toLocaleLowerCase()
  return [...new Set(source)].flatMap(id => {
    const summary = byId[id]
    if (!folder && (summary?.origin === 'subagent' || summary?.blank)) return []
    if (filter === UNFILED && membership.has(id)) return []
    if (filter !== ALL_FOLDERS && filter !== UNFILED && !folder) return []
    const row = { id, title: summary?.title || summary?.displayTitle || '', known: Boolean(summary), running: Boolean(summary?.running), folderId: membership.get(id) ?? null }
    if (needle && ![row.title, id].some(value => value.toLocaleLowerCase().includes(needle))) return []
    return [row]
  })
}

function fault(error) {
  return { code: typeof error?.code === 'string' ? error.code : 'session-folders/unavailable', message: typeof error?.message === 'string' ? error.message : '' }
}

/**
 * One owner-validated authority lease per connection generation.
 * transport.follow(signal, accept, lost, failed) must return a disposer.
 * A successful get enables visibility; only a followed baseline enables writes.
 */
export function createFolderClientStore(transport, { randomId = () => globalThis.crypto.randomUUID() } = {}) {
  let state = Object.freeze({ snapshot: null, authorized: false, writable: false, busy: false, phase: 'loading', error: null })
  const listeners = new Set()
  let epoch = 0, identity = null, connected = false, disposed = false, abort = null, stopFollow = null
  const publish = patch => {
    state = Object.freeze({ ...state, ...patch })
    for (const listener of [...listeners]) listener()
  }
  const valid = lease => !disposed && connected && lease === epoch && !abort?.signal.aborted
  const cancel = () => {
    abort?.abort()
    abort = null
    const stop = stopFollow
    stopFollow = null
    if (stop) Promise.resolve(stop()).catch(() => {})
  }
  const accept = (raw, lease, baseline = false) => {
    if (!valid(lease)) return false
    const snapshot = parseSnapshot(raw)
    if (state.snapshot && snapshot.serverId !== state.snapshot.serverId) {
      throw Object.assign(new Error('Host identity changed'), { code: 'session-folders/identity-changed' })
    }
    if (state.snapshot && snapshot.revision < state.snapshot.revision) return true
    publish({ snapshot, ...(baseline ? { phase: 'ready', writable: true } : {}) })
    return true
  }
  const failed = (error, lease) => {
    if (!valid(lease)) return
    const failure = fault(error)
    const forbidden = failure.code === 'session-folders/forbidden' || failure.code === 'remote-access/denied'
    const identityChanged = failure.code === 'session-folders/identity-changed'
    publish({ writable: false, busy: false, phase: 'error', error: failure, ...(forbidden || identityChanged ? { authorized: false, snapshot: null } : {}) })
  }
  async function reload({ preserveError = false } = {}) {
    if (disposed || !connected) return false
    cancel()
    const lease = ++epoch
    abort = new AbortController()
    publish({ writable: false, busy: false, phase: 'loading', ...(!preserveError ? { error: null } : {}) })
    try {
      const result = await transport.get(abort.signal)
      if (!valid(lease)) return false
      if (!result?.ok) throw result?.error ?? invalid()
      accept(result.value, lease)
      publish({ authorized: true, phase: 'syncing' })
      stopFollow = transport.follow(abort.signal,
        value => { try { accept(value, lease, true) } catch (error) { failed(error, lease) } },
        () => { if (valid(lease)) publish({ writable: false, phase: 'syncing' }) },
        error => failed(error, lease))
      return true
    } catch (error) {
      failed(error, lease)
      return false
    }
  }
  function setConnection(key, isConnected) {
    if (disposed) return
    const nextKey = key ?? null
    if (identity === nextKey && connected === Boolean(isConnected)) return
    identity = nextKey
    connected = Boolean(isConnected) && nextKey !== null
    ++epoch
    cancel()
    // A previous principal/host's names must never flash in a new generation.
    publish({ snapshot: null, authorized: false, writable: false, busy: false, phase: connected ? 'loading' : 'offline', error: null })
    if (connected) void reload()
  }
  async function mutate(operations) {
    if (!state.authorized || !state.writable || !state.snapshot || state.busy || !connected || disposed) return false
    const lease = epoch
    const request = { serverId: state.snapshot.serverId, baseRevision: state.snapshot.revision, mutationId: randomId(), operations }
    publish({ busy: true, error: null })
    try {
      // No automatic mutation replay: one gesture, one stable id, one atomic request.
      const result = await transport.apply(request, abort.signal)
      if (!valid(lease)) return false
      if (!result?.ok) {
        const failure = result?.error ?? invalid()
        if (failure.code === 'session-folders/conflict') {
          if (failure.details?.snapshot) accept(failure.details.snapshot, lease)
          publish({ busy: false, error: fault(failure) })
          if (!failure.details?.snapshot) await reload({ preserveError: true })
          return false
        }
        throw failure
      }
      accept(result.value, lease)
      publish({ busy: false })
      return true
    } catch (error) {
      failed(error, lease)
      return false
    }
  }
  return {
    getSnapshot: () => state,
    subscribe(listener) { listeners.add(listener); return () => listeners.delete(listener) },
    setConnection, reload, mutate,
    clearError() { publish({ error: null }) },
    dispose() { disposed = true; ++epoch; cancel(); listeners.clear() },
  }
}

