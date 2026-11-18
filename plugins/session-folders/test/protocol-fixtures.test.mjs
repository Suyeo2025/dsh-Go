import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { parseSnapshot } from '../src/remote.mjs'

const fixtures = JSON.parse(readFileSync(new URL('./fixtures/snapshots-v1.json', import.meta.url), 'utf8'))
for (const item of fixtures) {
  test(`shared wire fixture: ${item.name}`, () => {
    if (item.valid) assert.deepEqual(parseSnapshot(item.snapshot), item.snapshot)
    else assert.throws(() => parseSnapshot(item.snapshot))
  })
}
