// Exercise a separate test build against local stand-ins. Never issue a prompt
// until the running app has confirmed *all* executable paths are fixtures.
import assert from 'node:assert/strict'
import { execFileSync, spawn } from 'node:child_process'
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { createServer } from 'node:net'
import { setTimeout as delay } from 'node:timers/promises'
import { chromium, expect } from '@playwright/test'

assert.equal(process.platform, 'win32')
const id = 'com.alisor.opencouncil.uitests'
const exe = resolve('src-tauri/target/release/open-council.exe')
assert.ok(readFileSync(exe).includes(Buffer.from(id)), 'Build the isolated test app first')
const data = join(process.env.LOCALAPPDATA, id)
assert.ok(!existsSync(data), 'Use an empty test profile. Refusing to change existing data.')
const tmp = mkdtempSync(join(tmpdir(), 'oc-e2e-'))
const { bin, project } = JSON.parse(
  execFileSync(process.execPath, ['tests/standins/install.mjs', join(tmp, 'cli')], { encoding: 'utf8' }),
)
execFileSync('rustc', ['--edition', '2021', 'tests/standins/launcher.rs', '-o', join(bin, 'agy.exe')])
const commands = { claude: 'claude', codex: 'codex', deepseek: 'dsh', gemini: 'agy' }
for (const name of ['claude', 'codex', 'dsh']) copyFileSync(join(bin, 'agy.exe'), join(bin, name + '.exe'))
const port = await new Promise((resolve, reject) => {
  const server = createServer()
  server.once('error', reject)
  server.listen(0, '127.0.0.1', () => {
    const port = server.address().port
    server.close(() => resolve(port))
  })
})
const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => key.toUpperCase() !== 'PATH'))
Object.assign(env, {
  PATH: bin + ';' + process.env.PATH,
  STANDIN_NODE: process.execPath,
  WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS:
    '--remote-debugging-port=' + port + ' --remote-debugging-address=127.0.0.1 --disable-gpu',
  WEBVIEW2_USER_DATA_FOLDER: join(tmp, 'view'),
})
let app, browser, page
const errors = []
async function start() {
  app = spawn(exe, [], { env, cwd: project, stdio: ['ignore', 'pipe', 'pipe'] })
  app.stderr?.on('data', (buf) => console.error(String(buf)))
  const endpoint = 'http://127.0.0.1:' + port
  for (let attempt = 0; attempt < 150; attempt++) {
    assert.equal(app.exitCode, null, 'App exited unexpectedly')
    const pages = await fetch(endpoint + '/json/list')
      .then((r) => r.json())
      .catch(() => [])
    if (pages.length && attempt === 12) console.log(pages.map((p) => p.url.split('/').slice(0, 3).join('/')))
    if (pages.some((p) => p.url.startsWith('http://tauri.localhost/'))) break
    await delay(200)
  }
  console.log('WebView2 available')
  browser = await chromium.connectOverCDP(endpoint, { timeout: 8000 })
  // WebView2 may announce a target before the page has navigated.
  await expect
    .poll(
      () => {
        page = browser
          .contexts()
          .flatMap((c) => c.pages())
          .find((p) => p.url().startsWith('http://tauri.localhost/'))
        return Boolean(page)
      },
      { timeout: 10000, message: 'Missing Council webview' },
    )
    .toBe(true)
  page.setDefaultTimeout(6000)
  page.on('pageerror', (e) => errors.push(e.message))
  await page.locator('.sidebar').waitFor()
  assert.ok(existsSync(join(data, 'council.sqlite3')), 'Missing isolated database')
  const environment = await page.evaluate(() => window.__TAURI_INTERNALS__.invoke('environment'))
  for (const [member, exe] of Object.entries(commands)) {
    assert.equal(environment[member].available, true, member + ' unavailable')
    assert.equal(
      environment[member].detail.toLowerCase(),
      join(bin, exe + '.exe').toLowerCase(),
      member + ' is not a stand-in',
    )
  }
  console.log('Native window opened. All four executables are local fixtures.')
}
async function shutdown() {
  if (page && !page.isClosed())
    await page
      .evaluate(() => window.__TAURI_INTERNALS__.invoke('plugin:window|destroy', { label: 'main' }))
      .catch(() => {})
  if (browser) await browser.close().catch(() => {})
  if (app) {
    for (let i = 0; i < 30 && app.exitCode === null; i++) await delay(100)
    if (app.exitCode === null) app.kill()
  }
}
const button = (name) => page.getByRole('button', { name, exact: true })
const click = (name) => button(name).click()
const shot = async (name) => {
  mkdirSync('test-results', { recursive: true })
  await page.screenshot({ path: 'test-results/' + name + '.png', animations: 'disabled', timeout: 5000 })
}
try {
  await start()
  await shot('welcome')
  await page.locator('.intro').getByText('New chat').click()
  await page.locator('#sheet-chat-name').fill('Harbor weather station')
  await page.locator('#sheet-project-folder').fill(project)
  for (const label of await page.locator('.member-row').all()) {
    if (!(await label.locator('input').isChecked())) await label.click()
  }
  await click('Start chat')
  await expect(page.locator('h1')).toHaveText('Harbor weather station')
  await page.getByLabel('Ask independently').check()
  await page.locator('.composer textarea').fill('Check the prototype with the four test instruments.')
  await click('Send message')
  for (let i = 0; i < 4; i++) {
    await button('Review request').first().click()
    await page.locator('.permission').waitFor()
    if (!i) await shot('approval')
    await page.locator('.permission button').first().click()
    await expect(page.locator('.permission')).toHaveCount(0)
  }
  await expect(page.locator('.transcript-row')).toHaveCount(5)
  await expect(page.locator('.error-line')).toHaveCount(0)
  await expect(page.locator('.transcript-row').filter({ hasText: 'fixture reply · allowed' })).toHaveCount(4)
  await click('Close panel')
  await shot('conversation')
  console.log('Four concurrent requests approved and four answers saved.')
  await page.locator('.composer textarea').fill('@gemini Check again.')
  await click('Send message')
  await click('Review request')
  await page.locator('.permission button').last().click()
  await expect(page.locator('.transcript-row').last()).toContainText('gemini fixture follow-up · denied')
  await click('Close panel')
  await click('Where did we land?')
  await click('Request summary')
  await expect(page.locator('.transcript-row').last()).toContainText('fixture reply · denied')
  await expect(page.locator('.report-toggle')).toHaveCount(1)
  await click('Challenge the consensus')
  await click('Request challenge')
  await expect(page.locator('.report-toggle')).toHaveCount(2)
  await expect(page.locator('.transcript-row').last()).toContainText('fixture reply · denied')
  console.log('Session resume, denial, read-only summary and challenge passed.')
  await page.locator('.composer textarea').fill('@claude Cancel this.')
  await click('Send message')
  await button('Review request').waitFor()
  await click('Stop response')
  await expect(page.locator('.banner')).toHaveCount(0)
  await expect(button('Stop response')).toHaveCount(0)
  await expect(page.locator('.transcript-row').last()).toContainText('Cancel this.')
  await shutdown()
  await start()
  await click('Harbor weather station')
  await expect(page.locator('.transcript-row')).toHaveCount(10)
  await expect(page.locator('.error-line')).toHaveCount(0)
  assert.deepEqual(errors, [])
  console.log('Stop at approval and relaunch with saved transcript passed.')
  const { sampleChats } = await import('./demo.mjs')
  await page.evaluate(async (rows) => {
    for (const value of rows) await window.__TAURI_INTERNALS__.invoke('save_record', { kind: 'chat', value })
  }, sampleChats(project))
  await page.reload()
  await click('Observatory opening night')
  await expect(page.locator('.transcript-row')).toHaveCount(5)
  await page.evaluate(() => document.fonts.ready)
  await page.mouse.move(5, 5)
  await shot('observatory')
  await page.locator('.transcript-row').last().getByLabel('Quote reply').click()
  await page.locator('.draft-field').fill('Leave this in the observatory.')
  await click('Tide pool field guide')
  await expect(page.locator('.draft-field')).toHaveValue('')
  await expect(page.locator('.draft-quote')).toHaveCount(0)
  await click('Observatory opening night')
  await expect(page.locator('.draft-field')).toHaveValue('Leave this in the observatory.')
  await expect(page.locator('.draft-quote')).toHaveCount(1)
  await click('Remove quote')
  await page.locator('.draft-field').fill('')
  await click('Tide pool field guide')
  console.log('Draft text and quote stay in the right chat.')
  const scroller = page.locator('.transcript-scroll')
  const visible = async (i) =>
    await expect(page.locator('[data-message-id="moment-' + i + '"]')).toBeInViewport()
  await visible(131)
  await page.locator('[data-tick="moment-33"]').click()
  await visible(33)
  await page.locator('.member').first().click()
  await click('Close panel')
  await visible(33)
  await click('What changed')
  await click('Conversation')
  await visible(33)
  await page.keyboard.press('Control+f')
  await page.locator('#search-field').fill('Observation 60')
  await page.keyboard.press('Enter')
  await visible(60)
  await page.locator('.jump-latest').click()
  await visible(131)
  await scroller.hover()
  await page.mouse.wheel(0, -1550)
  await expect(page.locator('.jump-latest')).toBeVisible()
  let previous = await scroller.evaluate((e) => e.scrollTop)
  for (let i = 0; i < 12; i++) {
    await page.mouse.wheel(0, 170)
    await page.evaluate(() => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done))))
    const state = await scroller.evaluate((e) => {
      const box = e.getBoundingClientRect()
      return {
        top: e.scrollTop,
        covered: !!document
          .elementFromPoint(box.x + box.width / 2, box.y + box.height / 2)
          ?.closest('.transcript-list'),
      }
    })
    assert.ok(state.covered, 'Transcript went blank')
    assert.ok(state.top >= previous, 'Scroll jumped backwards')
    previous = state.top
  }
  await visible(131)
  console.log('132 messages, timeline, full-text search, panel switching and wheel scrolling passed.')
  const menu = async (row, pattern) => {
    await row.getByLabel('More message actions').click()
    await page.getByRole('menuitem', { name: pattern }).click()
  }
  const last = page.locator('.transcript-row').last()
  await menu(last, /Bookmark message/)
  await expect(page.locator('.sidebar .bookmark')).toHaveCount(1)
  await menu(last, /Branch from here/)
  await page.locator('.member-row').filter({ hasText: 'Gemini' }).click()
  await shot('branch')
  await click('Create branch')
  await expect(page.locator('h1')).toContainText('Branch 132')
  await expect(page.locator('.member')).toHaveCount(3)
  await expect(page.locator('.transcript-row')).toHaveCount(132)
  await click('From Tide pool field guide')
  await expect(page.locator('.member')).toHaveCount(2)
  await visible(131)
  await click('Observatory opening night')
  await menu(last, /Save decision/)
  await page.locator('dialog input[data-focus]').fill('Start and end with the same sky')
  await click('Save decision')
  await click('Project decisions')
  await click('Insert into draft')
  await expect(page.locator('.draft-field')).toHaveValue(/same sky/)
  await page.locator('.draft-field').fill('')
  await last.getByLabel('Cross-check reply').click()
  await page.locator('dialog select').selectOption('web')
  await click('Run check')
  await expect(page.locator('.message-footer')).toHaveCount(2)
  await click('View cross-check')
  await click('Ask author to reconsider')
  await click('Request revision')
  await expect(last).toContainText('Revision')
  await click('What changed')
  await expect(page.locator('.report .version').last()).toContainText('gemini fixture reply')
  await click('Conversation')
  console.log('Bookmarks, branching with a new member, project decisions, checks and revisions passed.')
  await page.keyboard.press('Control+Shift+n')
  await page.locator('#sheet-question').fill('Choose a route for the public trail.')
  await page.locator('#sheet-project-folder').fill(project)
  await page.locator('.round-control input[value="2"]').check()
  await click('Ask the council')
  await expect(page.locator('.message-card.verdict')).toHaveCount(1)
  await expect(page.locator('.error-line')).toHaveCount(0)
  await expect(page.getByLabel('Quote reply')).toHaveCount(0)
  await click('Redo verdict')
  await click('Run moderator')
  await expect(page.locator('h1')).toContainText('Redo')
  await expect(page.locator('.message-card.verdict')).toHaveCount(1)
  await click('Chat options')
  await click('Archive')
  await click('Archived chats')
  await page.locator('.chat-list').getByText(/Redo/).click()
  await click('Chat options')
  await click('Restore')
  await page.keyboard.press('Control+,')
  await page.getByLabel('Appearance', { exact: true }).selectOption('light')
  await click('Done')
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'light')
  await click('Observatory opening night')
  await expect(page.locator('h1')).toHaveText('Observatory opening night')
  await page.keyboard.press('Control+b')
  await expect(page.locator('.sidebar')).toBeHidden()
  await click('Show sidebar')
  console.log('Two-round verdict, redo, archive, restore, appearance and keyboard navigation passed.')
  assert.deepEqual(errors, [])
} catch (e) {
  console.error(e.message, errors)
  if (page && !page.isClosed()) {
    await shot('smoke-failure').catch(() => {})
    console.error(
      await page
        .locator('.error-note,.toast,.error-copy,.banner')
        .allTextContents()
        .catch(() => []),
    )
  }
  throw e
} finally {
  await shutdown()
  for (const dir of [data, tmp]) {
    for (let i = 0; i < 25; i++) {
      try {
        rmSync(dir, { force: true, recursive: true })
        break
      } catch (e) {
        if (i === 24) console.error(e.message)
        else await delay(200)
      }
    }
  }
}
