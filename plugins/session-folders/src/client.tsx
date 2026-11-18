import React, { useEffect, useId, useMemo, useState, useSyncExternalStore } from 'react'
import { RemoteStreamCarrierError } from '@deepseek-ai/dsh-api-gateway/client'
import { SESSION_FOLDERS_REMOTE } from './remote.mjs'
import { ALL_FOLDERS, UNFILED, canSaveFolderDraft, createFolderClientStore, folderMetadataStamp, isOwnerBaseline, projectSessionRows } from './client-state.mjs'
import stylesheet from './client.module.css'

// This is a Web plugin: no native App boundaries, Workspace mutations, or tag index.
export const inject = ['slots', 'remote', 'connection', 'sessions', 'uiWorkspace', 'locale']
const PANEL_ID = 'session-folders'
type Folder = { id: string; name: string; emoji?: string; tint?: number; sessionIds: readonly string[] }
type Snapshot = { protocolVersion: 1; serverId: string; revision: number; folders: readonly Folder[] }
type Result = { ok: true; value: Snapshot } | { ok: false; error: { code: string; message: string; details?: object } }
type FolderRemote = { get(signal?: AbortSignal): Promise<Result>; apply(request: unknown, signal?: AbortSignal): Promise<Result>; follow(signal: AbortSignal): AsyncIterable<Snapshot> }
type Source<T = any> = { getSnapshot(): T; subscribe(listener: () => void): () => void }
type Locale = Source<{ active: string }>
type Store = ReturnType<typeof createFolderClientStore>
type PanelProps = { store: Store; catalog: Source; localeSource: Locale; openSession(id: string): void; page?: boolean; close?: () => void }

const en = {
  title: 'Conversation folders', intro: 'Organize conversations across devices connected to this host. Workspaces and files stay unchanged.',
  all: 'All conversations', unfiled: 'Unfiled', create: 'Create folder', name: 'Folder name', createHint: 'For example, Server operations',
  search: 'Search conversations', searchHint: 'Title or conversation ID', refresh: 'Refresh', loading: 'Loading folders…', syncing: 'Reconnecting… Editing is paused until the host confirms the latest state.',
  offline: 'Disconnected. Reconnect to the host before editing folders.', saving: 'Saving…', synced: 'Synced with this host',
  emptyFolders: 'No folders yet. Create one, then move conversations into it below.', empty: 'No conversations here yet.', noMatch: 'No matching conversations. Try another search.',
  folderEmpty: 'This folder is empty. Use “All conversations” to move a conversation here.', untitled: 'Untitled conversation', unknown: 'Conversation unavailable in the current catalog; membership is preserved.',
  assignment: 'Move conversation to folder', open: 'Open conversation', unavailable: 'Unavailable conversation', more: 'Show more', shown: 'shown',
  edit: 'Edit folder', emoji: 'Marker (optional)', tint: 'Color', none: 'Default', save: 'Save changes', up: 'Move folder up', down: 'Move folder down',
  editConflict: 'This folder’s name or marker changed on another device while you were editing. Your draft is kept; discard it to load the latest version before saving.', discardDraft: 'Discard draft and load latest',
  delete: 'Delete folder', deleteWarning: 'Delete this folder? Conversations will become unfiled. No conversation or file will be deleted.', cancel: 'Cancel',
  nameInvalid: 'Enter a folder name with at most 64 characters.', emojiInvalid: 'The marker must have at most 32 characters.',
  conflict: 'Another device changed these folders. The latest state is shown; review it and try your change again.',
  storage: 'The host could not save or read folders. Nothing was replaced locally. Refresh before trying again.',
  forbidden: 'Only the owner of this host can manage conversation folders.', identity: 'The host identity changed. Refresh to load its folders.',
  failure: 'Could not synchronize folders. Refresh to retry; your conversations have not been changed.', invalid: 'The host returned invalid folder data. Editing is paused; refresh to retry.',
  colors: ['Blue', 'Lavender', 'Mauve', 'Coral', 'Wheat', 'Moss', 'Mint', 'Teal'],
}
const zh: typeof en = {
  title: '对话分类', intro: '分类会同步到连接此主机的其他设备，不改变工作区或文件。',
  all: '全部对话', unfiled: '未分类', create: '新建分类', name: '分类名称', createHint: '例如：whole 运维',
  search: '搜索对话', searchHint: '标题或对话 ID', refresh: '刷新', loading: '正在读取分类…', syncing: '正在重新连接…主机确认最新状态前，暂时无法编辑。',
  offline: '连接已断开。请重新连接主机后再编辑分类。', saving: '正在保存…', synced: '已与此主机同步',
  emptyFolders: '还没有分类。新建一个，再将下方的对话移入。', empty: '这里还没有对话。', noMatch: '没有匹配的对话，请换个搜索词。',
  folderEmpty: '这个分类还没有对话。可在“全部对话”中将对话移入。', untitled: '未命名对话', unknown: '当前会话列表暂不可用，归类关系仍保留。',
  assignment: '将对话移入分类', open: '打开对话', unavailable: '暂不可用的对话', more: '显示更多', shown: '已显示',
  edit: '编辑分类', emoji: '标记（可选）', tint: '颜色', none: '默认', save: '保存更改', up: '上移分类', down: '下移分类',
  editConflict: '编辑期间，其他设备更改了这个分类的名称或标记。草稿已保留；请先放弃草稿并读取最新内容，再进行修改。', discardDraft: '放弃草稿并读取最新内容',
  delete: '删除分类', deleteWarning: '确定删除这个分类？其中的对话会回到未分类，不会删除任何对话或文件。', cancel: '取消',
  nameInvalid: '请填写分类名称，最多 64 个字符。', emojiInvalid: '标记最多 32 个字符。',
  conflict: '其他设备已更改分类。这里已显示最新状态，请确认后重新操作。',
  storage: '主机未能保存或读取分类，本地没有覆盖任何数据。请刷新后重试。',
  forbidden: '只有此主机的所有者可以管理对话分类。', identity: '主机身份已变更，请刷新后读取它的分类。',
  failure: '分类同步失败。请刷新后重试，对话内容未被改变。', invalid: '主机返回了无效的分类数据。已暂停编辑，请刷新后重试。',
  colors: ['晴蓝', '薰衣', '藕荷', '珊瑚', '麦黄', '苔绿', '薄荷', '湖青'],
}
const strings = (locale: Locale) => locale.getSnapshot().active.startsWith('zh') ? zh : en
function FolderIcon({ size = 18 }: { size?: number }) {
  return <svg width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M3 7a2 2 0 0 1 2-2h5l2 2h7a2 2 0 0 1 2 2v10H3Z" /></svg>
}
function ArrowIcon({ down = false }: { down?: boolean }) {
  return <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d={down ? 'm6 9 6 6 6-6' : 'm6 15 6-6 6 6'} /></svg>
}
function errorText(error: { code: string } | null, t: typeof en) {
  if (!error) return ''
  switch (error.code) {
    case 'session-folders/conflict': return t.conflict
    case 'session-folders/storage-failed': return t.storage
    case 'session-folders/forbidden': case 'remote-access/denied': return t.forbidden
    case 'session-folders/identity-changed': return t.identity
    case 'session-folders/invalid': return t.invalid
    default: return t.failure
  }
}

function FolderEditor({ folder, folders, store, disabled, t }: { folder: Folder; folders: readonly Folder[]; store: Store; disabled: boolean; t: typeof en }) {
  const id = useId()
  const [name, setName] = useState(folder.name)
  const [emoji, setEmoji] = useState(folder.emoji ?? '')
  const [tint, setTint] = useState(folder.tint === undefined ? '' : String(folder.tint))
  const [confirmDelete, setConfirmDelete] = useState(false)
  const [error, setError] = useState('')
  const [baseline, setBaseline] = useState(() => folderMetadataStamp(folder))
  const currentStamp = folderMetadataStamp(folder)
  const draftStamp = folderMetadataStamp({ name, emoji, tint: tint === '' ? undefined : Number(tint) })
  const dirty = draftStamp !== baseline
  const metadataConflict = !canSaveFolderDraft(baseline, folder)
  const resetDraft = (latest: Folder) => {
    setName(latest.name); setEmoji(latest.emoji ?? ''); setTint(latest.tint === undefined ? '' : String(latest.tint))
    setBaseline(folderMetadataStamp(latest)); setError('')
  }
  useEffect(() => {
    // Only pristine fields follow remote metadata; membership updates leave drafts alone.
    if (!dirty && metadataConflict) resetDraft(folder)
  }, [currentStamp, dirty, baseline])
  const index = folders.findIndex(item => item.id === folder.id)
  const save = async (event: React.FormEvent) => {
    event.preventDefault()
    const latest = store.getSnapshot().snapshot?.folders.find(item => item.id === folder.id)
    if (!latest || !canSaveFolderDraft(baseline, latest)) { setError(t.editConflict); return }
    if (!name.trim() || Array.from(name.trim()).length > 64) { setError(t.nameInvalid); return }
    if (Array.from(emoji).length > 32) { setError(t.emojiInvalid); return }
    setError('')
    if (await store.mutate([{ type: 'update', folderId: folder.id, name: name.trim(), emoji: emoji || null, tint: tint === '' ? null : Number(tint) }])) {
      const committed = store.getSnapshot().snapshot?.folders.find(item => item.id === folder.id)
      if (committed) resetDraft(committed)
    }
  }
  return <section className="sf-editor" aria-label={t.edit}>
    <form className="sf-edit-form" onSubmit={save}>
      <label className="sf-field" htmlFor={`${id}-name`}>{t.name}<input id={`${id}-name`} value={name} onChange={e => setName(e.target.value)} disabled={disabled} maxLength={128} required /></label>
      <label className="sf-field sf-marker-field" htmlFor={`${id}-emoji`}>{t.emoji}<input id={`${id}-emoji`} value={emoji} onChange={e => setEmoji(e.target.value)} disabled={disabled} maxLength={64} /></label>
      <label className="sf-field sf-color-field" htmlFor={`${id}-tint`}>{t.tint}<select id={`${id}-tint`} value={tint} onChange={e => setTint(e.target.value)} disabled={disabled}><option value="">{t.none}</option>{t.colors.map((color, i) => <option key={i} value={i}>{color}</option>)}</select></label>
      <button className="sf-button" type="submit" disabled={disabled || metadataConflict}>{t.save}</button>
    </form>
    {(error || (dirty && metadataConflict)) && <p className="sf-error-text" role="alert">{error || t.editConflict}</p>}
    {(dirty || metadataConflict) && <button className="sf-button" type="button" onClick={() => resetDraft(folder)}>{t.discardDraft}</button>}
    <div className="sf-editor-actions">
      <button type="button" className="sf-icon-button" disabled={disabled || index <= 0} onClick={() => void store.mutate([{ type: 'reorder', folderId: folder.id, beforeId: folders[index - 1].id }])} aria-label={t.up} title={t.up}><ArrowIcon /></button>
      <button type="button" className="sf-icon-button" disabled={disabled || index < 0 || index >= folders.length - 1} onClick={() => void store.mutate([{ type: 'reorder', folderId: folder.id, beforeId: folders[index + 2]?.id ?? null }])} aria-label={t.down} title={t.down}><ArrowIcon down /></button>
      <button type="button" className="sf-button sf-danger" disabled={disabled} onClick={() => setConfirmDelete(true)}>{t.delete}</button>
    </div>
    {confirmDelete && <div className="sf-delete-confirm" role="group" aria-label={t.delete}>
      <p>{t.deleteWarning}</p><div className="sf-actions"><button className="sf-button" type="button" onClick={() => setConfirmDelete(false)}>{t.cancel}</button><button className="sf-button sf-danger" type="button" disabled={disabled} onClick={() => void store.mutate([{ type: 'delete', folderId: folder.id }]).then(ok => { if (ok) setConfirmDelete(false) })}>{t.delete}</button></div>
    </div>}
  </section>
}

export function FolderPanel({ store, catalog, localeSource, openSession, page = false, close }: PanelProps) {
  const state = useSyncExternalStore(store.subscribe, store.getSnapshot, store.getSnapshot)
  const sessions = useSyncExternalStore(catalog.subscribe.bind(catalog), catalog.getSnapshot.bind(catalog))
  useSyncExternalStore(localeSource.subscribe.bind(localeSource), localeSource.getSnapshot.bind(localeSource))
  const t = strings(localeSource)
  const [filter, setFilter] = useState(ALL_FOLDERS)
  const [query, setQuery] = useState('')
  const [name, setName] = useState('')
  const [localError, setLocalError] = useState('')
  const [limit, setLimit] = useState(50)
  const formId = useId()
  const folders: readonly Folder[] = state.snapshot?.folders ?? []
  const selected = folders.find(folder => folder.id === filter)
  useEffect(() => { if (filter !== ALL_FOLDERS && filter !== UNFILED && state.snapshot && !selected) setFilter(ALL_FOLDERS) }, [state.snapshot, filter, selected])
  useEffect(() => { setLimit(50) }, [filter, query])
  const rows = useMemo(() => state.snapshot ? projectSessionRows(sessions, state.snapshot, filter, query) : [], [sessions, state.snapshot, filter, query])
  const disabled = !state.writable || state.busy
  const create = async (event: React.FormEvent) => {
    event.preventDefault()
    if (!name.trim() || Array.from(name.trim()).length > 64) { setLocalError(t.nameInvalid); return }
    setLocalError('')
    const folder = { id: crypto.randomUUID(), name: name.trim(), sessionIds: [] }
    if (await store.mutate([{ type: 'create', folder }])) { setName(''); setFilter(folder.id) }
  }
  const selectFolder = (value: string) => { setFilter(value); setLocalError('') }
  const statusText = state.busy ? t.saving : state.phase === 'ready' ? t.synced : state.phase === 'offline' ? t.offline : state.phase === 'loading' ? t.loading : state.phase === 'syncing' ? t.syncing : ''
  return <div className={`sf-root${page ? ' sf-page' : ''}`}>
    <header className="sf-heading"><div><h2>{t.title}</h2><p>{t.intro}</p></div><button type="button" className="sf-button" onClick={() => void store.reload()} disabled={state.busy || state.phase === 'offline'}>{t.refresh}</button></header>
    <p className="sf-status" role="status" aria-live="polite">{statusText}</p>
    {(state.error || localError) && <div className="sf-error" role="alert"><p>{localError || errorText(state.error, t)}</p><button className="sf-button" type="button" disabled={state.busy || state.phase === 'offline'} onClick={() => { setLocalError(''); void store.reload() }}>{t.refresh}</button></div>}
    <form className="sf-create" onSubmit={create}>
      <label className="sf-field" htmlFor={`${formId}-create`}>{t.name}<input id={`${formId}-create`} placeholder={t.createHint} value={name} onChange={e => setName(e.target.value)} maxLength={128} disabled={disabled || folders.length >= 200} required /></label>
      <button className="sf-button sf-primary" type="submit" disabled={disabled || !name.trim() || folders.length >= 200}>{t.create}</button>
    </form>
    {state.snapshot && folders.length === 0 && <p className="sf-help">{t.emptyFolders}</p>}
    <div className="sf-browser">
      <nav className="sf-folder-nav" aria-label={t.title}>
        <button className="sf-folder" type="button" aria-current={filter === ALL_FOLDERS ? 'page' : undefined} onClick={() => selectFolder(ALL_FOLDERS)}><span>{t.all}</span></button>
        <button className="sf-folder" type="button" aria-current={filter === UNFILED ? 'page' : undefined} onClick={() => selectFolder(UNFILED)}><span>{t.unfiled}</span></button>
        {folders.map(folder => <button key={folder.id} type="button" className="sf-folder" data-tint={folder.tint} aria-current={filter === folder.id ? 'page' : undefined} onClick={() => selectFolder(folder.id)} title={folder.name}>{folder.emoji ? <span className="sf-user-marker" aria-hidden="true">{folder.emoji}</span> : <FolderIcon size={16} />}<span className="sf-folder-name">{folder.name}</span><span className="sf-count">{folder.sessionIds.length}</span></button>)}
      </nav>
      <section className="sf-conversations" aria-label={selected?.name ?? (filter === UNFILED ? t.unfiled : t.all)}>
        {selected && <FolderEditor key={`${state.snapshot.serverId}:${selected.id}`} folder={selected} folders={folders} store={store} disabled={disabled} t={t} />}
        <label className="sf-search sf-field" htmlFor={`${formId}-search`}>{t.search}<input id={`${formId}-search`} type="search" value={query} onChange={e => setQuery(e.target.value)} placeholder={t.searchHint} /></label>
        <ul className="sf-session-list">
          {rows.slice(0, limit).map(row => <li key={row.id} className="sf-session-row">
            <button className="sf-session-open" type="button" disabled={!row.known} title={row.known ? `${t.open}: ${row.title || t.untitled}` : t.unknown} onClick={() => {
              try { openSession(row.id); close?.() } catch { setLocalError(t.failure) }
            }}><span className="sf-session-title">{row.title || (row.known ? t.untitled : t.unavailable)}</span><span className="sf-session-id">{row.id}</span></button>
            <select className="sf-assignment" value={row.folderId ?? ''} aria-label={`${t.assignment}: ${row.title || row.id}`} disabled={disabled} onChange={e => void store.mutate([{ type: 'assign', sessionIds: [row.id], folderId: e.target.value || null }])}><option value="">{t.unfiled}</option>{folders.map(folder => <option value={folder.id} key={folder.id}>{folder.name}</option>)}</select>
          </li>)}
        </ul>
        {state.snapshot && rows.length === 0 && <p className="sf-empty">{query.trim() ? t.noMatch : selected ? t.folderEmpty : t.empty}</p>}
        {rows.length > 0 && <div className="sf-list-footer"><span>{t.shown} {Math.min(limit, rows.length)} / {rows.length}</span>{limit < rows.length && <button className="sf-button" type="button" onClick={() => setLimit(value => value + 50)}>{t.more}</button>}</div>}
      </section>
    </div>
  </div>
}

/** Mount generated Remote contracts before consuming the traced namespace. */
export async function apply(ctx: any) {
  const style = document.createElement('style')
  style.textContent = stylesheet
  document.head.appendChild(style)
  ctx.effect(() => () => style.remove())
  const unmount = await ctx.remote.$mount(SESSION_FOLDERS_REMOTE)
  const child = ctx.inject(['remote.sessionFolders', 'remote.remoteAccess'], (client: any) => {
    const namespace: FolderRemote = client.remote.sessionFolders
    const store = createFolderClientStore({
      get: (signal: AbortSignal) => namespace.get(signal),
      apply: (request: unknown, signal: AbortSignal) => namespace.apply(request, signal),
      follow: (_signal: AbortSignal, accept: (value: Snapshot) => void, lost: () => void, failed: (error: unknown) => void) => {
        const stream = client.remote.$stream({ name: 'Conversation folders', open: (signal: AbortSignal) => namespace.follow(signal), carrierFailed: lost, ended: () => new RemoteStreamCarrierError('Conversation folder stream ended') })
        let disposed = false
        void (async () => { try { for await (const item of stream) { if (disposed) break; accept(item.value); item.accept() } } catch (error) { if (!disposed) failed(error) } })()
        return () => { disposed = true; return stream.dispose() }
      },
    })
    let registrations: (() => void)[] = []
    let owner = false, generation: number | null = null, probe: AbortController | null = null
    const clearEntries = () => { for (const dispose of registrations.splice(0).reverse()) dispose() }
    const registerEntries = () => {
      clearEntries()
      if (!owner) return
      const label = strings(client.locale).title
      const ui = { store, catalog: client.sessions.list, localeSource: client.locale, openSession: (id: string) => client.uiWorkspace.openSession(id) }
      registrations = [
        client.slots.inject('main', () => client.slots.register({ name: 'main', key: PANEL_ID, inject: () => ({ ...ui, page: true }) }, FolderPanel)),
        client.slots.inject('sidebar.panellist', () => client.slots.register({ name: 'sidebar.panellist', id: PANEL_ID, order: 35, label }, FolderIcon)),
        client.slots.inject('settings.section', () => client.slots.register({ name: 'settings.section', id: PANEL_ID, order: 85, label, inject: () => ui }, FolderPanel)),
        client.slots.inject('settings.section.icon', () => client.slots.register({ name: 'settings.section.icon', id: PANEL_ID }, FolderIcon)),
      ]
    }
    let activeLocale = client.locale.getSnapshot().active
    const offLocale = client.locale.subscribe(() => { const next = client.locale.getSnapshot().active; if (next !== activeLocale) { activeLocale = next; registerEntries() } })
    const syncConnection = () => {
      const current = client.connection.generation.getSnapshot()
      const connected = client.connection.state.getSnapshot() === 'connected'
      const key = connected && current ? current.id : null
      if (generation === key) return
      generation = key
      probe?.abort()
      probe = null
      owner = false
      clearEntries()
      store.setConnection(null, false)
      if (key === null) return
      const lifetime = new AbortController()
      probe = lifetime
      void (async () => {
        // Owner is a first-class baseline flag, NOT inferred from global grants.
        const access = client.remote.$stream({ name: 'Conversation folder owner check', open: (signal: AbortSignal) => client.remote.remoteAccess.follow(signal), ended: () => new RemoteStreamCarrierError('Owner check ended before baseline') })
        const stop = () => { void access.dispose() }
        lifetime.signal.addEventListener('abort', stop, { once: true })
        try {
          for await (const item of access) {
            if (lifetime.signal.aborted || generation !== key) return
            owner = isOwnerBaseline(item.value)
            item.accept()
            if (owner) { registerEntries(); store.setConnection(key, true) }
            break
          }
        } catch { /* No owner baseline: do not expose an owner-only entry. */ }
        finally { lifetime.signal.removeEventListener('abort', stop); await access.dispose() }
      })()
    }
    const offGeneration = client.connection.generation.subscribe(syncConnection)
    const offConnection = client.connection.state.subscribe(syncConnection)
    syncConnection()
    client.effect(() => () => { probe?.abort(); offGeneration(); offConnection(); offLocale(); clearEntries(); store.dispose() })
  })
  return async () => { await child.dispose(); await unmount(); style.remove() }
}
