import { copyFileSync, mkdirSync, writeFileSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'

if (process.argv.length !== 3) {
  console.error('Usage: node install.mjs <new isolated directory>')
  process.exit(1)
}

const root = resolve(process.argv[2])
mkdirSync(root)
const bin = join(root, 'bin')
const project = join(root, 'project with spaces')
const fixture = join(root, 'cli.mjs')
copyFileSync(new URL('./cli.mjs', import.meta.url), fixture)
mkdirSync(project)
for (const [member, entry] of [
  ['claude', '@anthropic-ai/claude-code/cli.js'],
  ['codex', '@openai/codex/bin/codex.js'],
  ['deepseek', '@deepseek-ai/dsh/lib/bin.js'],
]) {
  const script = join(bin, 'node_modules', entry)
  mkdirSync(dirname(script), { recursive: true })
  const url = JSON.stringify(pathToFileURL(fixture).href)
  writeFileSync(script, `void import(${url}).then(({ serve }) => serve(${JSON.stringify(member)}));\n`)
}
const search = join(bin, 'node_modules/pi-web-access/dist/mcp-cli.js')
mkdirSync(dirname(search), { recursive: true })
writeFileSync(search, 'throw new Error("The fixture must never invoke a search tool.");\n')
console.log(JSON.stringify({ bin, nodeDirectory: dirname(process.execPath), project, fixture }))
