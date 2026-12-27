// This helper runs only when explicitly acquiring Aster reference frames.
import fs from 'node:fs';
import path from 'node:path';
import {createRequire} from 'node:module';
import {pathToFileURL} from 'node:url';

const spec = JSON.parse(fs.readFileSync('capture.json'));
const office = path.join(spec.aster, 'packages/office');
const req = createRequire(path.join(office, 'package.json'));
const {createRsbuild} = await import(pathToFileURL(req.resolve('@rsbuild/core')));
const {pluginReact} = await import(pathToFileURL(req.resolve('@rsbuild/plugin-react')));
const {chromium} = createRequire(path.join(spec.aster, 'apps/studio/package.json'))('@playwright/test');

const modules = path.join(office, 'node_modules');
const builder = await createRsbuild({
  cwd: process.cwd(),
  rsbuildConfig: {
    plugins: [pluginReact()],
    source: {entry: {index: './editor.jsx'}},
    resolve: {alias: {react: path.join(modules, 'react'), 'react-dom': path.join(modules, 'react-dom')}},
    tools: {rspack: {resolve: {modules: ['node_modules', modules]}}},
    dev: {hmr: false, liveReload: false, lazyCompilation: false},
    output: {distPath: {root: './web'}},
    server: {host: '127.0.0.1', port: 0},
  },
});
const ready = {
  document: '.work-document-page [role="textbox"][contenteditable="true"]',
  spreadsheet: 'canvas.fortune-sheet-canvas',
  presentation: '[data-presentation-geometry-state="idle"] [data-slide-element-id]',
  markdown: '[aria-label^="Markdown"]:is(textarea, [contenteditable])',
  pdf: '.work-pdf-embed[aria-busy="false"]',
};

// These clipped reference rectangles are diagnostic only. The full screenshot is always graded.
function visibleRegions() {
  const regions = [];
  const selectors = [
    '.work-office-ribbon-tabs-row', '.work-office-ribbon-panel', '.work-office-ribbon-group',
    '.work-office-status', '.work-document-workspace', '.work-document-page',
    '.work-spreadsheet-workspace', '.work-spreadsheet-footer', '.fortune-sheet-canvas',
    '.work-presentation-workspace', '[data-slide-thumbnail]', '[data-slide-element-id]',
    '.work-markdown-pane', '.work-markdown-canvas', '.work-pdf-toolbar', '.work-pdf-embed',
    '[role=toolbar]', '[role=tab]', '[role=textbox]', 'textarea', 'button', 'input',
  ];
  for (const element of document.querySelectorAll(selectors.join(','))) {
    if (!element.checkVisibility({visibilityProperty: true, opacityProperty: true})) continue;
    const rect = element.getBoundingClientRect();
    let l = Math.max(0, rect.left), t = Math.max(0, rect.top);
    let r = Math.min(innerWidth, rect.right), b = Math.min(innerHeight, rect.bottom);
    for (let parent = element.parentElement; parent; parent = parent.parentElement) {
      const style = getComputedStyle(parent);
      const clip = parent.getBoundingClientRect();
      if (style.overflowX !== 'visible') { l = Math.max(l, clip.left); r = Math.min(r, clip.right); }
      if (style.overflowY !== 'visible') { t = Math.max(t, clip.top); b = Math.min(b, clip.bottom); }
    }
    if (r <= l || b <= t) continue;
    const kind = selectors.find(selector => element.matches(selector));
    const label = (element.getAttribute('aria-label') || element.title ||
        (element.matches('button,[role=tab]') ? element.innerText : '')).slice(0, 100);
    const d = window.devicePixelRatio;
    const box = [Math.floor(l*d), Math.floor(t*d), Math.ceil(r*d), Math.ceil(b*d)];
    regions.push({kind, label, box});
  }
  if (!regions.length) throw Error('Missing visible Office components');
  return regions;
}

async function capture(browser, url, scene) {
  const {surface, locale, theme, width, height, dpr, fixture, name} = scene;
  const context = await browser.newContext({
    locale, colorScheme: theme, viewport: {width, height}, deviceScaleFactor: dpr,
    timezoneId: 'Asia/Shanghai', reducedMotion: 'reduce',
  });
  const page = await context.newPage();
  const errors = [];
  page.on('pageerror', e => errors.push(e.message));
  page.on('response', response => {
    if (response.status() >= 400) errors.push(response.status() + ' ' + response.url());
  });
  try {
    await page.clock.setFixedTime(new Date('2026-01-01T00:00:00Z'));
    await context.route(/^https?:/, route => {
      if (new URL(route.request().url()).origin === new URL(url).origin) return route.continue();
      // EmbedPDF probes for an optional stamp catalog even without stamp annotations.
      // Stay offline. Other external asset requests mean the fixture is incomplete.
      const optional = 'https://cdn.jsdelivr.net/npm/@embedpdf/default-stamps/';
      if (!route.request().url().startsWith(optional)) {
        errors.push('Unexpected remote request ' + route.request().url().split('?')[0]);
      }
      return route.abort();
    });
    await page.goto(url);
    await page.waitForFunction(() => Boolean(window.openOffice));
    await page.evaluate(o => window.openOffice(o), {
      surface, locale, theme, file: path.basename(fixture), bytes: fs.readFileSync(fixture, 'base64'),
    });
    await page.locator(ready[surface]).first().waitFor({state: 'visible'});
    if (surface === 'pdf') {
      // The enabled control confirms the viewer worker is ready, even when CSS hides it.
      await page.locator('[data-pdf-page-organizer-trigger]:not(:disabled)').waitFor({state: 'attached'});
    }
    await page.waitForLoadState('networkidle');
    await page.evaluate(() => document.fonts.ready);
    // Reject transient frames instead of hiding unstable regions with a mask.
    const screenshot = () => page.screenshot({animations: 'disabled', scale: 'device'});
    let previous = await screenshot();
    for (let i = 0; i < 10; i++) {
      await page.waitForTimeout(200);
      const current = await screenshot();
      if (current.equals(previous)) {
        const error = await page.evaluate(() => window.editorError);
        if (error || errors.length) throw Error(error || errors.join(', '));
        fs.writeFileSync(path.join(spec.output, name + '.png'), current, {flag:'wx'});
        const regions = await page.evaluate(visibleRegions);
        fs.writeFileSync(path.join(spec.output, name + '.regions.json'), JSON.stringify(regions), {flag:'wx'});
        console.log('Aster', name);
        return;
      }
      previous = current;
    }
    throw Error('Unstable Aster frame');
  } catch (error) {
    console.error(name, errors, await page.evaluate(() => [window.editorError,document.body.innerText.slice(0,300)]));
    throw error;
  } finally {
    await context.close();
  }
}

const {server, urls} = await builder.startDevServer();
let browser;
try {
  const args = ['--force-color-profile=srgb', '--disable-gpu', '--disable-accelerated-2d-canvas'];
  browser = await chromium.launch({executablePath: spec.chromium, args});
  for (const scene of spec.scenes) await capture(browser, urls[0], scene);
  fs.writeFileSync('browser.json', JSON.stringify({version: browser.version(), node: process.version, args}));
} finally {
  await browser?.close();
  await server.close();
}
