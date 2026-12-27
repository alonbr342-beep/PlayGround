#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="${PROJECT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
PROJECT_DIR="$(cd "$PROJECT_DIR" && pwd)"
: "${CAPTURE_URL:?Set CAPTURE_URL to the exact preview URL.}"
: "${CAPTURE_DIR:?Set CAPTURE_DIR to an evidence directory outside the project.}"

/usr/bin/time -p node -e 'const u=new URL(process.argv[1]); if (!["http:","https:"].includes(u.protocol)) throw new Error("CAPTURE_URL must use HTTP or HTTPS")' "$CAPTURE_URL"
/usr/bin/time -p node -e 'const p=require("node:path"); const root=p.resolve(process.argv[1])+p.sep, out=p.resolve(process.argv[2]); if(out===root.slice(0,-1)||out.startsWith(root)) throw new Error("CAPTURE_DIR must be outside PROJECT_DIR")' "$PROJECT_DIR" "$CAPTURE_DIR"
/usr/bin/time -p mkdir -p "$CAPTURE_DIR"

/usr/bin/time -p node --input-type=module <<'NODE'
import { createRequire } from 'node:module'
import { join, resolve } from 'node:path'
import { readFileSync } from 'node:fs'

const runtime = join(process.env.HOME, '.local/share/omgithub-playwright')
const require = createRequire(join(runtime, 'package.json'))
const { chromium } = require('playwright')
const config = JSON.parse(readFileSync(join(runtime, process.platform === 'darwin' ? 'metal.json' : 'linux.json'), 'utf8'))
if (process.platform === 'linux') process.env.DISPLAY ||= ':' + readFileSync(join(runtime, 'display'), 'utf8').trim()
const url = process.env.CAPTURE_URL
const output = resolve(process.env.CAPTURE_DIR)
const readySelector = process.env.CAPTURE_READY_SELECTOR || 'body'
const transient = error => Object.assign(error instanceof Error ? error : new Error(String(error)), { exitCode: 75 })
let browser
let exitCode = 0
try {
  try {
    browser = await chromium.launch({ ...config.browser.launchOptions, timeout: 30000 })
  } catch (error) {
    throw transient(error)
  }
  for (const [name, width, height] of [['desktop', 1280, 900], ['mobile', 390, 844]]) {
    let page
    const renderErrors = []
    try {
      page = await browser.newPage({ viewport: { width, height }, deviceScaleFactor: 1 })
      page.setDefaultTimeout(30000)
      page.on('pageerror', error => renderErrors.push(error.message))
      page.on('response', response => {
        try {
          if (response.status() >= 400 && new URL(response.url()).origin === new URL(url).origin) {
            renderErrors.push(`HTTP ${response.status()} for ${response.url()}`)
          }
        } catch {}
      })
      let response
      try {
        response = await page.goto(url, { waitUntil: 'load', timeout: 45000 })
      } catch (error) {
        throw transient(error)
      }
      if (!response?.ok()) {
        const status = response?.status()
        const error = new Error(`Preview returned HTTP ${status ?? 'no response'}: ${url}`)
        error.exitCode = !status || [408, 429, 500, 502, 503, 504].includes(status) ? 75 : 1
        throw error
      }
      await page.locator(readySelector).waitFor({ state: 'visible' })
      await page.waitForFunction(() => document.fonts.status === 'loaded')
      const rendered = await page.locator('body').innerText()
      if (!rendered.trim()) throw new Error(`The page rendered no visible text at ${url}`)
      await page.waitForTimeout(800)
      try {
        await page.screenshot({ path: join(output, `final-${name}.png`), timeout: 30000 })
      } catch (error) {
        if (!browser.isConnected() || error.name === 'TimeoutError') throw transient(error)
        throw error
      }
      console.log(`Saved ${name} capture (${width}x${height}) from ${url}`)
      if (renderErrors.length) throw new Error(`Rendering errors: ${renderErrors.join('; ')}`)
    } catch (error) {
      console.error(error)
      exitCode = error.exitCode || 1
      break
    } finally {
      if (page) {
        try { await page.close() } catch (error) {
          console.error(error)
          if (!exitCode) exitCode = 75
        }
      }
    }
  }
} catch (error) {
  console.error(error)
  exitCode = error.exitCode || 1
} finally {
  if (browser) {
    try { await browser.close() } catch (error) {
      console.error(error)
      if (!exitCode) exitCode = 75
    }
  }
}
process.exitCode = exitCode
NODE
