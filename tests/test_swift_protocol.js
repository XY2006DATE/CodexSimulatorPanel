// Run with node --test tests/test_swift_protocol.js. No connected device is required.
'use strict';

const assert = require('node:assert/strict');
const { spawn, spawnSync } = require('node:child_process');
const { cpSync, existsSync, mkdtempSync, readFileSync, readdirSync, renameSync, rmSync, statSync } = require('node:fs');
const { createInterface } = require('node:readline');
const { tmpdir } = require('node:os');
const { join } = require('node:path');
const test = require('node:test');

const root = join(__dirname, '../plugins/ios-simulator');
const read = path => readFileSync(join(root, path), 'utf8');
const plugin = JSON.parse(read('.codex-plugin/plugin.json'));
const server = JSON.parse(read('.mcp.json')).mcpServers['ios-simulator'];
const home = mkdtempSync(join(tmpdir(), 'simulator-protocol-'));
test.after(() => rmSync(home, { recursive: true, force: true }));
const marks = join(home, 'Library/Caches/CodexSimulatorPanel/sidebar-' + plugin.version);
const uri = 'ui://ios-simulator/panel';
const udid = '11111111-2222-3333-4444-abcdefABCDEF';
const protocol = '2026-07-28';
const _meta = { 'io.modelcontextprotocol/protocolVersion': protocol };
const rpc = (id, method, params = {}) => ({ jsonrpc: '2.0', id, method, params });
const call = (name, args) => ({ name, arguments: args });

// Use the installation's actual launch command. Send the batch without waiting
// for individual replies, then close stdin. Replies can arrive in any order.
function exchange(requests) {
  const input = requests.map(r => typeof r === 'string' ? r : JSON.stringify(r)).join('\n') + '\n';
  const run = spawnSync(server.command, server.args, {
    cwd: root, env: { ...process.env, HOME: home, CFFIXED_USER_HOME: home },
    input, encoding: 'utf8', timeout: 120000, maxBuffer: 4 * 1024 * 1024,
  });
  assert.ifError(run.error);
  assert.equal(run.status, 0, run.stderr);
  const replies = new Map();
  for (const line of run.stdout.trimEnd().split('\n')) {
    const response = JSON.parse(line);
    assert.equal(response.jsonrpc, '2.0');
    assert.notEqual('result' in response, 'error' in response);
    assert.ok(!replies.has(response.id), 'duplicate reply to ' + response.id);
    replies.set(response.id, response);
  }
  return replies;
}

function batch(requests) {
  const replies = exchange(requests);
  assert.equal(replies.size, requests.length);
  return requests.map(({ id }) => {
    const response = replies.get(id);
    assert.ok(response, 'missing reply to ' + id);
    assert.equal(response.error, undefined, JSON.stringify(response.error));
    return response.result;
  });
}

test('the native stdio entry ignores notifications without opening a device or reading resources', () => {
  assert.equal(server.type, 'stdio');
  assert.doesNotMatch([server.command, ...server.args].join(' '), /python|\.py\b/i);
  const replies = exchange([
    rpc(undefined, 'notifications/initialized'),
    rpc(undefined, 'tools/call', call('simulator_panel', { udid })),
    rpc(undefined, 'resources/read', { uri }),
    rpc(0, 'ping'),
  ]);
  assert.equal(replies.size, 1);
  assert.deepEqual(replies.get(0).result, {});
  for (const stage of ['entry-called', 'view-read', 'device-connected']) {
    assert.equal(existsSync(join(marks, stage)), false);
  }
});

test('handshake, discovery, legacy protocols and versioned complete results', () => {
  const versions = ['2024-11-05', '2025-03-26', '2025-06-18', '2025-11-25', 'unknown'];
  const init = batch(versions.map(version => rpc(version, 'initialize', { protocolVersion: version })));
  const { serverInfo, capabilities } = init[0];
  assert.equal(serverInfo.version, plugin.version);
  assert.equal(serverInfo.name, plugin.name);
  assert.deepEqual(capabilities, { tools: {}, resources: {} });
  assert.deepEqual(init.map(info => info.protocolVersion), [...versions.slice(0, -1), '2025-11-25']);
  const [discovery, listed, entry, legacy] = batch([
    rpc(1, 'server/discover'), rpc(2, 'tools/list', { _meta }),
    rpc(3, 'tools/call', { ...call('simulator_panel', {}), _meta }),
    rpc(4, 'tools/call', call('simulator_panel', {})),
  ]);
  assert.ok(discovery.supportedVersions.includes(protocol));
  assert.equal(discovery.cacheScope, 'private');
  assert.deepEqual(discovery.capabilities, capabilities);
  assert.deepEqual(discovery._meta['io.modelcontextprotocol/serverInfo'], serverInfo);
  for (const result of [discovery, listed, entry]) assert.equal(result.resultType, 'complete');
  assert.equal(legacy.resultType, undefined);
  assert.deepEqual(legacy.structuredContent, { mode: 'sidebar' });
});

test('only the UI component can use the live viewer and device power command', () => {
  const [{ tools }] = batch([rpc(1, 'tools/list')]);
  const names = ['panel', 'viewer', 'window', 'status', 'detach', 'devices', 'action'];
  assert.deepEqual(tools.map(t => t.name), names.map(name => 'simulator_' + name));
  const [panel, viewer, window, ...others] = tools;
  assert.equal(panel._meta.ui.resourceUri, uri);
  assert.deepEqual(panel._meta['openai/ui'].entrypoints, [{ type: 'thread' }]);
  assert.deepEqual(viewer._meta.ui.visibility, ['app']);
  const live = viewer.inputSchema.properties;
  assert.deepEqual(viewer.inputSchema.required, ['op']);
  for (const op of ['connect', 'frame', 'down', 'move', 'up', 'cancel', 'close', 'shutdown']) {
    assert.ok(live.op.enum.includes(op), op);
  }
  assert.deepEqual(live.width, { type: 'integer', minimum: 1, maximum: 8192 });
  assert.deepEqual(live.height, live.width);
  assert.deepEqual(live.since, { type: 'integer', minimum: 0, maximum: 2147483647 });
  assert.deepEqual(window.inputSchema.properties.mode.enum, ['split', 'floating']);
  assert.equal(window.inputSchema.properties.mode.default, 'split');
  assert.equal(window.inputSchema.properties.compact.type, 'boolean');
  for (const item of tools) assert.equal(item.inputSchema.additionalProperties, false);
  for (const item of others) assert.equal(item.inputSchema.properties.compact, undefined);
  assert.deepEqual([window, ...others].map(t => t.annotations.readOnlyHint), [false, true, false, true, false]);
  const action = tools.at(-1).inputSchema;
  assert.deepEqual(new Set(action.required), new Set(['udid', 'action']));
  assert.deepEqual(new Set(action.properties.action.enum),
    new Set(['tap', 'drag', 'home', 'launch', 'screenshot', 'button', 'capture', 'rotate', 'test']));
  assert.deepEqual(action.properties.direction.enum, ['left', 'right']);
  assert.deepEqual(action.properties.button.enum, ['lock', 'volumeUp', 'volumeDown', 'back', 'recents']);
});

test('sidebar entry uses a stable URI and the local SVG without opening a device', () => {
  const [init, listed, resources, templates, readResult, entry] = batch([
    rpc(0, 'initialize'), rpc(1, 'tools/list'), rpc(2, 'resources/list'),
    rpc(3, 'resources/templates/list'), rpc(4, 'resources/read', { uri, _meta }),
    rpc(5, 'tools/call', call('simulator_panel', { udid })),
  ]);
  assert.deepEqual(templates.resourceTemplates, []);
  assert.equal(resources.resources.length, 1);
  assert.equal(readResult.resultType, 'complete');
  assert.equal(readResult.contents.length, 1);
  const [resource] = resources.resources, [content] = readResult.contents;
  for (const item of [resource, content]) {
    assert.equal(item.uri, uri);
    assert.equal(item.mimeType, 'text/html;profile=mcp-app');
  }
  const svg = read(plugin.interface.logo);
  assert.equal(svg, read(plugin.interface.composerIcon));
  for (const item of [init.serverInfo, listed.tools[0], resource]) {
    assert.equal(item.icons[0].src, 'data:image/svg+xml;base64,' + Buffer.from(svg).toString('base64'));
  }
  assert.equal(content.text, read('assets/simulator.html'));
  assert.ok(content.text.includes("version: '" + plugin.version + "'"));
  assert.deepEqual(content._meta.ui.csp, { connectDomains: [], resourceDomains: [] });
  assert.equal(content._meta['openai/ui'].preferredDisplayMode, 'fullscreen');
  assert.deepEqual(entry.structuredContent, { mode: 'sidebar', udid });
  assert.equal(entry._meta, undefined);
  assert.deepEqual(readdirSync(marks).sort(), ['entry-called', 'tools-listed', 'view-read']);
  for (const mark of readdirSync(marks)) assert.equal(statSync(join(marks, mark)).size, 0);
});

test('a running server still serves its own panel after the installer removes its directory', async t => {
  const cwd = join(home, 'install'), backup = join(home, 'backup');
  cpSync(root, cwd, { recursive: true });
  const child = spawn(server.command, server.args, {
    cwd, env: { ...process.env, HOME: home, CFFIXED_USER_HOME: home }, stdio: ['pipe', 'pipe', 'inherit'],
  });
  t.after(() => child.stdin.end());
  const lines = createInterface({ input: child.stdout })[Symbol.asyncIterator]();
  let id = 0;
  async function query(method, params) {
    child.stdin.write(JSON.stringify(rpc(++id, method, params)) + '\n');
    const reply = JSON.parse((await lines.next()).value);
    assert.equal(reply.id, id);
    return reply;
  }
  assert.equal((await query('initialize')).result.serverInfo.version, plugin.version);
  renameSync(cwd, backup);
  rmSync(backup, { recursive: true });
  for (const address of [uri, uri + '-v3.2.0', uri + '-v3.4.0', uri + '-v3.6.1']) {
    const result = await query('resources/read', { uri: address });
    const [content] = result.result.contents;
    assert.equal(content.uri, address);
    assert.equal(content.text, read('assets/simulator.html'));
  }
  for (const suffix of ['-v', '-v3..0', '-v3.2.0/', '-v3.2.0\n', '-v3.2.0?file=x', '/../x']) {
    assert.equal((await query('resources/read', { uri: uri + suffix })).error.code, -32602);
  }
});

test('RPC errors preserve request IDs, reject malformed input and recover on the next line', () => {
  const replies = exchange([
    '{', rpc(1, 'unknown'), rpc('2', 'tools/call', { name: 'simulator_panel', udid }),
    rpc(3, 'resources/read', { uri: uri + '/wrong' }), rpc(4, 'tools/list', []), rpc(5, 'ping'),
  ]);
  assert.equal(replies.size, 6);
  for (const [id, code] of [[null, -32700], [1, -32601], ['2', -32602], [3, -32602], [4, -32602]]) {
    assert.equal(replies.get(id).error.code, code);
  }
  assert.deepEqual(replies.get(5).result, {});
  for (const request of ['null', '[]', rpc(true, 'ping'), rpc(null, 'ping'), rpc(1.5, 'ping')]) {
    const invalid = exchange([request]);
    assert.equal(invalid.size, 1);
    assert.equal(invalid.get(null).error.code, -32600);
  }
});

test('reject invalid shapes, numeric coercion, out-of-range values and unintended targets', () => {
  const invalid = [call('simulator_nonexistent', {}), call('simulator_panel', null),
    call('simulator_panel', { udid, extra: true }), call('simulator_action', { action: 'home' })];
  for (const bad of ['booted', 'all', '', udid + '\n', udid + ' ', false, null, [], {}]) {
    invalid.push(call('simulator_panel', { udid: bad }));
  }
  for (const compact of ['true', 0, 1, null]) invalid.push(call('simulator_window', { udid, compact }));
  for (const mode of ['Split', 'sidebar', false, null]) invalid.push(call('simulator_window', { udid, mode }));
  for (const name of ['simulator_devices', 'simulator_status', 'simulator_detach']) {
    invalid.push(call(name, { mode: 'split' }), call(name, { compact: true }));
  }
  const tap = { action: 'tap', x: 0, y: 1 };
  const actions = [
    { action: 'shutdown' }, { action: 'tap', x: 0 }, { action: 'drag', x: 0, y: 1, ex: 1 },
    { action: 'drag', x: 0, y: 1, ex: true, ey: 0 }, { action: 'home', x: 0 },
    { action: 'rotate', direction: 'up' }, { action: 'button', button: 'erase' },
    { action: 'launch', bundle_id: 'cn.demo', args: ['--reset'] },
    ...['nodot', 'a.b\n', 'cn.demo --reset', '../bad', null].map(bundle_id => ({ action: 'launch', bundle_id })),
    ...[true, false, '0', -0.01, 1.01, null].map(x => ({ ...tap, x })),
    ...[true, '1', 0.049, 2.001].map(duration => ({ ...tap, duration })),
  ];
  for (const event of actions) invalid.push(call('simulator_action', { udid, ...event }));
  const session = 'missing-session';
  const frame = { session, op: 'frame', width: 600, height: 900 };
  for (const args of [
    { op: 'unknown' }, { op: 'down', session, x: 0 }, { op: 'shutdown', session, udid },
    { op: 'frame', session, since: 1 }, { op: 'frame', session, width: 600 },
    ...[true, 0, 8193, 1.5, '20', null].map(width => ({ ...frame, width })),
    ...[false, 1.1, -1, 2147483648].map(since => ({ ...frame, since })),
  ]) invalid.push(call('simulator_viewer', args));
  // Compare to a well-formed request with the same unbound session. A stale
  // handle by itself must not cause validation regressions to go unnoticed.
  const probe = call('simulator_viewer', { ...frame, width: 8192, height: 1, since: 2147483647 });
  const [stale, ...results] = batch([probe, ...invalid].map((params, id) => rpc(id, 'tools/call', params)));
  assert.equal(stale.isError, true);
  for (const [index, result] of results.entries()) {
    assert.equal(result.isError, true, JSON.stringify(invalid[index]));
    assert.equal(result.content[0].type, 'text');
    assert.ok(!JSON.stringify(result).includes(session));
    if (invalid[index].name === 'simulator_viewer') assert.notDeepEqual(result, stale);
  }
});

test('pipelined small requests and large responses survive EOF with distinct string and integer IDs', () => {
  const requests = Array.from({ length: 256 }, (_, i) => {
    const id = i % 2 === 0 ? i / 2 : String((i - 1) / 2);
    return i % 32 ? rpc(id, 'ping') : rpc(id, 'resources/read', { uri });
  });
  const results = batch(requests);
  for (const [index, result] of results.entries()) {
    if (index % 32) assert.deepEqual(result, {});
    else assert.equal(result.contents[0].text, read('assets/simulator.html'));
  }
});

test('physical UDIDs are explicit and test plans reject ambiguous targets and injected fields', () => {
  const hardware = '00008150-0000123456789ABC';
  const plan = { action: 'test', udid: hardware, bundle_id: 'local.qa.app', steps: [
    { action: 'tapElement', element: 'Next', timeout: 1 }, { action: 'expect', element: 'Done', timeout: 15 },
  ] };
  const bad = [
    call('simulator_window', { udid: hardware }), call('simulator_panel', { udid: hardware + '\n' }),
    call('simulator_viewer', { op: 'devices', udid: hardware }),
    ...[{ udid }, { steps: [] }, { steps: plan.steps.slice(0, 1) }, { steps: Array(13).fill(plan.steps[1]) },
      { bundle_id: '--foo' }, { steps: [{ action: 'expect', element: '  ' }] },
      ...[0, 16, true, '1', null].map(timeout => ({ steps: [{ ...plan.steps[1], timeout }] })),
      { steps: [{ action: 'tap', x: 0, y: 0, timeout: 2 }, plan.steps[1]] },
      ...[{ action: 'launch', bundle_id: 'other.app' }, { action: 'drag', x: 1, y: 0 },
          { action: 'tap', x: true, y: 0 }, { action: 'tapElement', element: 'Next', udid }]
        .map(step => ({ steps: [step, plan.steps[1]] }))].map(patch => call('simulator_action', { ...plan, ...patch })),
  ];
  const [entry, valid, ...rejected] = batch([call('simulator_panel', { udid: hardware }),
    call('simulator_action', plan), ...bad].map((params,id) => rpc(id, 'tools/call', params)));
  assert.equal(entry.structuredContent.udid, hardware);
  assert.match(valid.content[0].text, /请先在侧栏打开/);
  for (const result of rejected) {
    assert.equal(result.isError, true);
    assert.notDeepEqual(result, valid);
  }
});

test('stopping a physical test requires the session and run UUID with no overrides', () => {
  const stop = { op: 'stopTest', session: 'absent', testID: udid };
  const [valid, ...invalid] = batch([stop, { ...stop, testID: undefined }, { ...stop, testID: 'invalid' },
    { ...stop, udid }, { ...stop, action: 'test' }].map((args, id) => rpc(id, 'tools/call', call('simulator_viewer', args))));
  assert.match(valid.content[0].text, /连接已结束/);
  for (const result of invalid) {
    assert.equal(result.isError, true);
    assert.notDeepEqual(result, valid);
  }
});

test('only the viewer can request mouse control and completed gestures, with no device override', () => {
  const stroke = { op: 'stroke', session: 'missing', x: 0, y: 1, ex: .6, ey: .2, duration: .1 };
  const request = (args) => call('simulator_viewer',args);
  const [valid, ...invalid] = batch([request(stroke),
    ...[{ duration: null }, { duration: undefined }, { x: true }, { ex: 2 }, { udid }, { extra: 1 },
        { duration: 2.1 }].map(value => request({...stroke, ...value})),
    request({op:'mouseStart', session:'missing', udid}), request({op:'mouseStop', session:'missing', x:0}),
    call('simulator_action', {action:'stroke', udid}), call('simulator_action', {action:'mouseStart', udid}),
  ].map((params,id)=>rpc(id,'tools/call',params)));
  assert.match(valid.content[0].text, /连接已结束/);
  for (const result of invalid) {
    assert.equal(result.isError, true);
    assert.notDeepEqual(result, valid);
  }
});

test('Android AVDs require an explicit name and cannot enter iOS-only paths', () => {
  const avd = 'android:Pixel_8-API.35';
  const launch = {udid: avd, action: 'launch', bundle_id: 'org.example.my_app'};
  const invalid = ['android:', 'android:-flag', 'android:../avd', 'android:qa\n', 'android:abc;foo',
    'emulator-5554', '127.0.0.1:5555'].map(id => call('simulator_panel', {udid:id}));
  invalid.push(call('simulator_window', {udid:avd}), call('simulator_action', {...launch, udid}),
    call('simulator_action', {...launch, action:'test', steps:[{action:'expect',element:'OK'}]}),
    call('simulator_action', {...launch, bundle_id:'org.example;echo'}));
  const [panel, action, ...bad] = batch([call('simulator_panel',{udid:avd}),
    call('simulator_action',launch), ...invalid].map((params,id) => rpc(id,'tools/call',params)));
  assert.equal(panel.structuredContent.udid, avd);
  assert.match(action.content[0].text, /请先在侧栏打开/);
  for (const result of bad) {
    assert.equal(result.isError, true);
    assert.notDeepEqual(result, action);
  }
});
