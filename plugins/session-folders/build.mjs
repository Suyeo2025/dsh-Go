import { build } from 'esbuild'
import { mkdir, writeFile } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'
import { dirname, join } from 'node:path'

const root = dirname(fileURLToPath(import.meta.url))
const lib = join(root, 'lib')
await mkdir(lib, { recursive: true })

// Build in a source checkout only. Do not delete a loaded installation's lib
// directory: old clients and in-flight requests may still need those bytes.
await build({
  entryPoints: [join(root, 'src/host.ts')],
  outfile: join(lib, 'index.js'),
  bundle: true,
  platform: 'node',
  format: 'esm',
  target: 'node24',
  external: ['@deepseek-ai/*', 'zod'],
  sourcemap: 'linked',
})

const client = await build({
  entryPoints: [join(root, 'src/client.tsx')],
  bundle: true,
  platform: 'browser',
  format: 'cjs',
  target: 'es2022',
  jsx: 'transform',
  write: false,
  outfile: join(lib, 'client.js'),
  loader: { '.module.css': 'text', '.css': 'text' },
  external: ['react', 'react-dom', 'react/jsx-runtime', '@deepseek-ai/*'],
})
const source = client.outputFiles[0].text
await writeFile(join(lib, 'client.js'),
  `window.__ModuleLoader__.load({id:"dsh-session-folders",factory:(require)=>{var module={exports:{}};var exports=module.exports;\n${source}\nreturn module.exports;}});\n`)
console.log('Built dsh-session-folders host and Web bundles')
