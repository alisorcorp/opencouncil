// Package the same source artwork and font that ship with the Mac client.
import { copyFileSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

process.chdir(fileURLToPath(new URL('..', import.meta.url)))
const app = '../app/Council'
const icons = app + '/Icons.xcassets'
const brand = 'public/brand'
mkdirSync(brand, { recursive: true })
for (const name of ['claude', 'codex', 'deepseek', 'gemini', 'user']) {
  copyFileSync(icons + '/avatar-' + name + '.imageset/avatar-' + name + '@2x.png', brand + '/' + name + '.png')
}
for (const mode of ['light', 'dark']) {
  const file = '/council-' + mode + '.svg'
  copyFileSync(icons + '/opencouncil-logo.imageset' + file, brand + file)
}
for (const name of ['InstrumentSans.ttf', 'InstrumentSans-Italic.ttf', 'OFL.txt']) {
  copyFileSync('../app/Resources/Fonts/' + name, brand + '/' + name)
}
const icoDir = 'src-tauri/icons'
mkdirSync(icoDir, { recursive: true })
const original = app + '/AppIcon.xcassets/AppIcon.appiconset/icon_'
const sizes = [16, 32, 64, 128, 256]
const images = sizes.map((n) => readFileSync(original + (n === 64 ? '32x32@2x' : n + 'x' + n) + '.png'))
const index = Buffer.alloc(6 + images.length * 16)
index.writeUInt16LE(1, 2)
index.writeUInt16LE(images.length, 4)
let offset = index.length
images.forEach((png, i) => {
  const j = 6 + i * 16
  index[j] = index[j + 1] = sizes[i] % 256
  index.writeUInt16LE(1, j + 4)
  index.writeUInt16LE(32, j + 6)
  index.writeUInt32LE(png.length, j + 8)
  index.writeUInt32LE(offset, j + 12)
  offset += png.length
})
writeFileSync(icoDir + '/icon.ico', Buffer.concat([index, ...images]))
copyFileSync(original + '256x256.png', icoDir + '/icon.png')
