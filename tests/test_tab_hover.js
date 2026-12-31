// Optional browser regression. Run with Playwright and Chromium installed.
'use strict';
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const test = require('node:test');
const html = readFileSync(join(__dirname, '../plugins/ios-simulator/assets/simulator.html'), 'utf8');

test('a device tab has one hover surface and two independent click targets', async t => {
  try { require.resolve('playwright'); }
  catch { return t.skip('Install Playwright to run the browser regression'); }
  const { chromium } = require('playwright');
  const browser = await chromium.launch({ channel: process.env.PANEL_BROWSER || undefined });
  t.after(() => browser.close());
  const page = await browser.newPage();
  await page.setContent('<iframe style="width:100%;height:600px;border:none"></iframe>');
  await page.evaluate(source => {
    const devices = [
      { udid: 'one', name: 'iPad', os: 'iPadOS 27' },
      { udid: 'two', name: 'iPhone Air', os: 'iOS 27', kind: 'physical' },
    ];
    const image = document.createElement('canvas').toDataURL('image/jpeg').split(',')[1];
    const frame = document.querySelector('iframe');
    window.commands = [];
    window.addEventListener('message', ({data: {id, method, params}}) => {
      if (id == null) return;
      const args = params?.arguments;
      let result = { structuredContent: {ok: true} };
      if (method === 'ui/initialize') result = {hostContext: {}};
      if (args?.op === 'devices') result = {structuredContent: {devices}};
      if (args?.op === 'connect') {
        const device = devices.find(d => d.udid === args.udid) || devices[0];
        result = { structuredContent: device, _meta: {session: device.udid, frameIDs: true, frameBounds: true} };
      }
      if (args?.op === 'frame') {
        result = { _meta: {frameID: 1, stream: 'usb', ...(args.since ? {unchanged: true} : {jpeg: image})} };
      } else if (args) window.commands.push(args);
      frame.contentWindow.postMessage({jsonrpc: '2.0', id, result}, '*');
    });
    frame.srcdoc = source;
  }, html);
  const panel = page.frameLocator('iframe');
  await panel.locator('.tab').waitFor();
  await panel.locator('#add').click();
  await panel.locator('#list button').filter({hasText: 'iPhone Air'}).click();
  await panel.locator('body[data-physical=true][data-state=live]').waitFor();
  for (const colorScheme of ['light', 'dark']) {
    await page.emulateMedia({ colorScheme });
    for (const width of [320, 500]) {
      await page.setViewportSize({ width, height: 650 });
      for (const active of [true, false]) {
        const tab = panel.locator('.tab[data-active="' + active + '"]');
        const style = () => tab.evaluate(el =>
          [el, ...el.children].map(item => getComputedStyle(item).backgroundColor));
        await page.mouse.move(1, 1);
        const rest = await style();
        const title = tab.locator('button').first(), close = tab.locator('button').last();
        await title.hover();
        const highlight = await style();
        assert.notEqual(highlight[0], rest[0]);
        assert.deepEqual(highlight.slice(1), ['rgba(0, 0, 0, 0)', 'rgba(0, 0, 0, 0)']);
        const box = await close.boundingBox();
        for (const x of [box.x - 1, box.x, box.x + 1, box.x + box.width / 2]) {
          await page.mouse.move(x, box.y + box.height / 2);
          assert.deepEqual(await style(), highlight);
        }
      }
    }
  }
  await panel.locator('.tab[data-active=false] button').first().click();
  await panel.locator('.tab[data-active=false] button').last().click();
  assert.equal(await panel.locator('.tab').count(), 1);
  assert.match(await panel.locator('.tab').innerText(), /iPad/);
  await page.waitForFunction(() => window.commands.some(c => c.op === 'close'));
  const actions = await page.evaluate(() => window.commands.filter(c => ['close', 'shutdown'].includes(c.op)));
  assert.deepEqual(actions, [{op: 'close', session: 'two'}]);
});
