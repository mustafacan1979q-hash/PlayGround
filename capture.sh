#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$PROJECT_DIR"
: "${CAPTURE_URL:?Set CAPTURE_URL to the exact preview URL}"
: "${CAPTURE_DIR:?Set CAPTURE_DIR to an evidence directory outside the project}"

/usr/bin/time -p node --input-type=module <<'CAPTURE'
import { createRequire } from 'node:module';
import { mkdirSync, readFileSync } from 'node:fs';
import { isAbsolute, relative, resolve, join } from 'node:path';
import { pathToFileURL } from 'node:url';

const started = performance.now();
const elapsed = (label, at) => console.log(`timing ${label}: ${((performance.now() - at) / 1000).toFixed(2)}s`);
const url = process.env.CAPTURE_URL;
const output = resolve(process.env.CAPTURE_DIR);
const project = resolve(process.cwd());
if (!url) throw Object.assign(new Error('CAPTURE_URL is required.'), { exitCode: 1 });
if (!process.env.CAPTURE_DIR || !isAbsolute(output) || (!relative(project, output).startsWith('..') && relative(project, output) !== '')) {
  throw Object.assign(new Error('CAPTURE_DIR must be an absolute path outside the project.'), { exitCode: 1 });
}
mkdirSync(output, { recursive: true });
const runtime = join(process.env.HOME || '/home/runner', '.local/share/omgithub-playwright');
const require = createRequire(join(runtime, 'package.json'));
let chromium, config;
try {
  ({ chromium } = require('playwright'));
  config = JSON.parse(readFileSync(join(runtime, process.platform === 'darwin' ? 'metal.json' : 'linux.json'), 'utf8'));
} catch (error) {
  console.error(`Browser setup unavailable: ${error.message}`);
  process.exitCode = 75;
}
if (!process.exitCode) {
  if (process.platform === 'linux') {
    try { process.env.DISPLAY ||= ':' + readFileSync(join(runtime, 'display'), 'utf8').trim(); }
    catch (error) { console.error(`Display setup unavailable: ${error.message}`); process.exitCode = 75; }
  }
}
let browser;
const transient = error => Object.assign(error, { exitCode: 75 });
try {
  if (process.exitCode) throw Object.assign(new Error('Browser prerequisites are unavailable.'), { exitCode: 75 });
  let mark = performance.now();
  browser = await chromium.launch({ ...config.browser.launchOptions, timeout: 30000 }).catch(error => { throw transient(error); });
  elapsed('browser launch', mark);
  const origin = new URL(url).origin;
  for (const [name, width, height] of [['desktop', 1280, 800], ['mobile', 390, 844]]) {
    mark = performance.now();
    const page = await browser.newPage({ viewport: { width, height }, deviceScaleFactor: 1, isMobile: name === 'mobile', hasTouch: name === 'mobile' });
    page.setDefaultTimeout(30000);
    const failures = [];
    page.on('pageerror', error => failures.push(`page error: ${error.message}`));
    page.on('response', response => {
      if (response.status() >= 400 && new URL(response.url()).origin === origin) failures.push(`HTTP ${response.status()}: ${response.url()}`);
    });
    let response;
    try { response = await page.goto(url, { waitUntil: 'load', timeout: 45000 }); }
    catch (error) { await page.close().catch(() => {}); throw transient(error); }
    if (!response?.ok()) {
      await page.close().catch(() => {});
      const status = response?.status();
      throw Object.assign(new Error(`Preview returned HTTP ${status ?? 'no response'} for ${url}`), {
        exitCode: !status || [408, 429, 500, 502, 503, 504].includes(status) ? 75 : 1,
      });
    }
    try {
      await page.locator('#game').waitFor({ state: 'visible', timeout: 30000 });
      await page.waitForFunction(() => document.fonts.status === 'loaded' && document.querySelector('#game')?.getBoundingClientRect().width > 0);
      const rendered = await page.evaluate(() => ({
        title: document.title,
        canvas: !!document.querySelector('#game')?.getContext('2d'),
        heading: document.querySelector('#intro h1')?.textContent?.trim(),
        width: document.querySelector('#game')?.getBoundingClientRect().width,
      }));
      if (!rendered.canvas || rendered.heading !== 'THE HOLLOW' || rendered.width < 250) {
        throw new Error(`Game did not render correctly: ${JSON.stringify(rendered)}`);
      }
      await page.screenshot({ path: join(output, `final-${name}.png`), fullPage: false, timeout: 30000 });
      if (failures.length) throw new Error(`Browser rendering errors: ${failures.join('; ')}`);
      console.log(`Captured ${name} ${width}x${height}: ${rendered.title}`);
    } catch (error) {
      if (error.name === 'TimeoutError' || !browser.isConnected()) throw transient(error);
      throw error;
    } finally {
      await page.close().catch(() => {});
    }
    elapsed(`${name} navigation/render/capture`, mark);
  }
} catch (error) {
  console.error(error);
  process.exitCode ||= error.exitCode || 1;
} finally {
  if (browser) {
    const mark = performance.now();
    try { await browser.close(); }
    catch (error) { console.error(`Browser close failed: ${error.message}`); process.exitCode ||= 75; }
    elapsed('browser close', mark);
  }
  elapsed('total capture', started);
}
CAPTURE
