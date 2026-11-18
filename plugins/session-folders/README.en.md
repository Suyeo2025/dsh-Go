# Shared conversation folders

[中文](README.md)

One host-authoritative folder inventory for dsh-Go and DSH Web. A folder organizes conversations; it never creates a filesystem directory or changes a session's cwd, workspace, log, or another plugin's tags.

## Use

The Web sidebar's **Conversation folders** entry and the settings section open the same panel. Create, rename, mark, reorder, assign/unassign and open conversations there without replacing the official workspace sidebar.

A compatible App backs up its original local folder document before importing it once. Names, markers, memberships and folder order are shared; collapse state, filters and current pages remain device-local. Empty folders and members absent from the current catalog are retained. Deleting a folder does not delete conversations.

Only the host owner can read, modify or follow this inventory. Restricted sharing peers cannot discover folder names, counts or members, even if an overly broad global Remote permission was granted.

## Data safety

The service uses a dedicated `session_folders` storageDomain unit and a single transactional root. Explicit revision-checked commands replace unsafe full-list synchronization. A successful durable write precedes acknowledgement and publication. Conflicts refresh the authority and require the user to redo the action.

Legacy import sources are permanently consumed. Reconnects, lost acknowledgements and restarts cannot duplicate an import or resurrect a folder deleted on the Web. Equal names from different sources are preserved as independent identities, never guessed to be the same folder. Import never steals a membership already assigned by the host.

Corrupt storage, failed writes and denied authentication are errors, not empty successful inventories. Shared data is read-only while disconnected; v1 has no offline mutation queue. The original local feature remains available before first shared admission and is clearly labelled as not synchronized.

This is a single-host-writer service. Do not enable multiple host processes against the same DSH_HOME storage root. Atomic JSON publication is not a cross-process transaction.

## Build and verification

Requires Node 24.9+ and compatible DSH 0.2.2-rc.1 APIs. Official host peers are supplied by DSH. Local development may resolve compatible installed peers read-only; do not modify the installation's source.

```sh
npm ci --ignore-scripts --legacy-peer-deps
npm run build
npm test
```

No install lifecycle scripts run; builds are explicit. Build and test in the source checkout, then install the local package with the DSH plugin manager. Never build inside a loaded production installation or delete its `lib` directory. Web output uses DSH's ModuleLoader; it does not require a replacement Vite server.

Tests exercise real Cordis/Typert/Gateway/RemoteAccess/storageDomain/JSON components, owner and restricted peers, durability, CAS conflicts, write failure, idempotency and import anti-resurrection. The Web state machine and Dart client share snapshot wire fixtures. Do not use real user conversations for destructive test cases.

## Protocol and rollback

Remotes are `sessionFolders/get`, `sessionFolders/apply`, and `sessionFolders/follow`. A snapshot is `{protocolVersion:1,serverId,revision,folders}`. Apply takes explicit create/update/delete/assign/reorder/restore/import operations, an original baseRevision, and a stable mutationId. Host and browser descriptors share the strict definitions in `src/remote.mjs`; Dart verifies the same fixture boundaries.

To roll back, disable this plugin without deleting its storage unit or the App's migration backups. A migrated App does not silently return to a second writable local authority when the plugin is unavailable: it retains its display cache and reports synchronization unavailable.

Installing the plugin is not proof that folders on the user's phone have migrated. The compatible App must perform that migration on the actual device and receive a host acknowledgement. Development tests cannot substitute for that outcome.
