// Run with node --test tests/test_sidebar_view.js. No host, device or browser is used.
'use strict';

const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

const html = readFileSync(join(__dirname, '../plugins/ios-simulator/assets/simulator.html'), 'utf8');
const script = new vm.Script(html.split('<script>')[1].split('</script>')[0], { filename: 'simulator.html' });
const settle = () => new Promise(resolve => setImmediate(resolve));
const current = { frameBounds: true, frameIDs: true };

async function mount({ name = 'iPhone Air', capabilities = current, raw = false } = {}) {
  const events = {}, elements = {}, messages = [], frames = new Map(), timers = new Map();
  let resize, show, serial = 0, now = 1000, bitmap, paints = 0, decodes = 0;
  const listen = (event, fn) => { events[event] = fn; };
  function element(key) {
    return elements[key] ||= {
      clientWidth: 390, clientHeight: 850, offsetHeight: 36, hidden: key === '#picker' || key === '#touch' || key === 'canvas',
      dataset: {}, style: { setProperty(k, v) { this[k] = v; } },
      children: [], value: '', setAttribute(k, v) { this[k] = v; },
      replaceChildren(...items) { this.children = items; },
      append(...items) { this.children.push(...items); }, scrollIntoView() {}, focus() {},
      addEventListener: listen,
      getContext: () => ({ drawImage() { paints++; }, clearRect() {} }),
      setPointerCapture(id) { this.captured = id; },
      hasPointerCapture(id) { return this.captured === id; },
      releasePointerCapture() { this.captured = null; },
      getBoundingClientRect() {
        const width = parseFloat(this.style.width), height = parseFloat(this.style.height);
        return { width, height, left: (stage.clientWidth - width) / 2, top: (stage.clientHeight - height) / 2 };
      },
    };
  }
  const canvas = element('canvas'), stage = element('main'), dot = element('#touch');
  if (raw) canvas.onpointerrawupdate = null;

  // Timers and animation frames advance independently. Never wait for wall-clock rendering.
  const host = { postMessage: message => messages.push(structuredClone(message)) };
  const env = {
    Date: { now: () => now }, parent: host, innerWidth: 402, devicePixelRatio: 2, performance: { now: () => now },
    document: { createElement: () => element(++serial), querySelector: element, documentElement: element('html'), body: { dataset: {} },
                hidden: false, addEventListener: listen },
    addEventListener: listen, Blob, atob,
    createImageBitmap: async () => { decodes++; return { ...bitmap, close() {} }; },
    ResizeObserver: class { constructor(cb) { resize = cb; } observe() {} },
    IntersectionObserver: class { constructor(cb) { show = () => cb([{ isIntersecting: true }]); } observe() {} },
    setTimeout(fn, ms) { timers.set(++serial, { at: now + ms, fn }); return serial; },
    clearTimeout: id => timers.delete(id),
    requestAnimationFrame(fn) { frames.set(++serial, fn); return serial; },
    cancelAnimationFrame: id => frames.delete(id),
  };
  env.window = env;
  script.runInNewContext(env);
  function advance(ms) {
    const end = now + ms;
    for (;;) {
      const next = [...timers].sort((a, b) => a[1].at - b[1].at)[0];
      if (!next || next[1].at > end) break;
      timers.delete(next[0]);
      now = next[1].at;
      next[1].fn();
    }
    now = end;
  }
  function send(message, source = host) {
    events.message({ source, data: { jsonrpc: '2.0', ...message } });
    return settle();
  }
  const calls = op => messages.filter(m => m.params?.arguments?.op === op);
  const args = op => calls(op).at(-1).params.arguments;
  const reply = (op, result = {}) => send({ id: calls(op).at(-1).id, result });
  const connect = session => reply('connect', {
    structuredContent: { name, os: 'iOS 26.5', udid: 'abc' }, _meta: { session, ...capabilities },
  });
  function animate() {
    assert.equal(frames.size, 1, 'expected one pending animation frame');
    const [id, fn] = frames.entries().next().value;
    frames.delete(id);
    fn();
    return args('frame');
  }
  function image(frameID = 1, width = 768, height = 1664, rotation) {
    bitmap = { width, height };
    return reply('frame', { _meta: { ...bitmap, frameID, jpeg: 'AQID', rotation } });
  }
  function pointer(kind, x = .5, y = .5) {
    const rect = canvas.getBoundingClientRect();
    const type = kind === 'move' && raw ? 'pointerrawupdate' : 'pointer' + kind;
    (canvas['on' + type] || events[type])({
      type, pointerId: 3, button: 0, isPrimary: true, preventDefault() {},
      clientX: rect.left + x * rect.width, clientY: rect.top + y * rect.height,
    });
  }
  function hide(hidden) { env.document.hidden = hidden; events.visibilitychange(); }

  assert.equal(messages[0].method, 'ui/initialize');
  const handshake = { id: messages[0].id, result: { hostContext: {} } };
  await send(handshake, {});
  assert.equal(messages.length, 1, 'ignored message from another window');
  await send(handshake);
  assert.equal(messages[1].method, 'ui/notifications/initialized');
  await send({ method: 'ui/notifications/tool-result', params: { structuredContent: { udid: 'abc' } } });
  assert.equal(calls('connect').length, 0, 'preloading must not open a device');
  show();
  await settle();
  assert.equal(args('connect').udid, 'abc');
  await connect('one');
  return { env, elements, canvas, stage, dot, messages, events, frames, calls, args, send, reply, connect,
           resize, advance, animate, image, pointer, hide, counts: () => [decodes, paints] };
}

test('quick tap submits down first and refreshes without waiting for its reply or another animation frame', async () => {
  const v = await mount();
  v.animate();
  v.advance(24);  // Decoding the last frame already used up the 60 Hz budget.
  await v.image();
  v.pointer('down');
  assert.equal(v.dot.hidden, false);
  v.pointer('up');
  assert.equal(v.dot.hidden, true);
  assert.equal(v.frames.size, 0);
  assert.equal(v.calls('up').length, 0);
  v.advance(0);
  assert.equal(v.calls('frame').length, 2);
  assert.ok(v.calls('down')[0].id < v.calls('frame')[1].id);
  await v.reply('down');
  assert.equal(v.calls('up').length, 1);
  await v.reply('up');
  v.advance(10);
  await v.image(2);
  v.advance(7);
  assert.equal(v.calls('frame').length, 3, 'next refresh budget starts at request time');
});

for (const raw of [false, true]) {
  test('drag coalesces pending motion, preserves order and clamps coordinates, raw=' + raw, async () => {
    const v = await mount({ raw });
    v.animate();
    await v.image();
    v.pointer('down', .25, .75);
    v.pointer('move', .5, .25);
    v.pointer('move', .75, .125);
    v.pointer('up', 1.1, -.1);
    assert.equal(v.dot.hidden, true);
    assert.equal(v.calls('move').length, 0);
    await v.reply('down');
    assert.equal(v.calls('move').length, 1);
    assert.deepEqual(v.args('move'), { op: 'move', session: 'one', x: .75, y: .125 });
    await v.reply('move');
    assert.deepEqual(v.args('up'), { op: 'up', session: 'one', x: 1, y: 0 });
  });
}

test('wheel gesture ends once after inactivity and leaves no touch indicator', async () => {
  const v = await mount();
  v.animate();
  await v.image();
  const { width, height, left, top } = v.canvas.getBoundingClientRect();
  const wheel = () => v.events.wheel({ type: 'wheel', clientX: left + width / 2, clientY: top + height / 2,
                                      deltaX: 0, deltaY: height / 8, deltaMode: 0, preventDefault() {} });
  wheel();
  await v.reply('down');
  await v.reply('move');
  v.advance(40);
  wheel();
  await v.reply('move');
  v.advance(40);
  assert.equal(v.calls('up').length, 0);
  v.advance(100);
  assert.equal(v.calls('down').length, 1);
  assert.equal(v.calls('up').length, 1);
  assert.equal(v.args('up').y, .25);
  assert.equal(v.dot.hidden, true);
});

test('Retina sizing, single in-flight request, stable frame IDs and resize during touch', async () => {
  const v = await mount({ name: 'iPad Pro' });
  const first = v.animate();
  assert.equal(first.since, 0);
  assert.equal(first.width, 688);
  assert.equal(first.height, 918);
  v.resize();
  assert.equal(v.frames.size, 0);
  await v.image(7, 688, 917);
  assert.equal(parseFloat(v.elements['#housing'].style.width), 374);
  assert.equal(v.animate().since, 7);
  await v.reply('frame', { _meta: { unchanged: true, frameID: 7 } });
  assert.deepEqual(v.counts(), [1, 1]);
  v.pointer('down');
  await v.reply('down');
  v.env.devicePixelRatio = 1.25;
  v.stage.clientWidth = 300;
  v.resize();
  v.resize();
  v.advance(50);
  assert.equal(v.calls('frame').length, 3);
  const resized = v.args('frame');
  assert.equal(resized.width, Math.round(parseFloat(v.canvas.style.width) * 1.25));
  assert.ok(resized.width < first.width);
  const sizes = () => v.messages.filter(m => m.method === 'ui/notifications/size-changed').length;
  const before = sizes();
  await v.image(8, resized.width, resized.height);
  assert.equal(sizes(), before);
  assert.equal(v.calls('cancel').length, 0);
  assert.equal(v.canvas.captured, 3);
  v.advance(20);
  assert.equal(v.args('frame').since, 8);
  await v.image(9, resized.height, resized.width);
  assert.equal(v.calls('cancel').length, 1, 'rotation cancels active touch');
  assert.equal(v.dot.hidden, true);
});

function checkPower(v, state) {
  const button = v.elements['#power'];
  const label = { live: '关闭模拟器', off: '启动模拟器', idle: '连接模拟器', busy: v.elements['#notice'].textContent }[state];
  assert.equal(v.env.document.body.dataset.state, state);
  assert.equal(button.disabled, state === 'busy');
  assert.equal(button.title, label);
  assert.equal(button.ariaLabel, label);
}

const poweredOff = { structuredContent: { udid: 'abc', state: 'Shutdown' } };

test('hidden view cancels input and stops refreshing, reconnect discards stale frames', async () => {
  const v = await mount();
  v.animate();
  await v.image();
  v.pointer('down');
  await v.reply('down');
  v.hide(true);
  assert.equal(v.dot.hidden, true);
  assert.equal(v.calls('cancel').length, 1);
  await v.reply('cancel');
  v.advance(500);
  assert.equal(v.frames.size, 0);
  assert.equal(v.calls('frame').length, 1);
  v.hide(false);
  assert.equal(v.animate().since, 0);
  // A host cancellation while the first restored frame is in flight is only a detach.
  await v.send({ method: 'ui/notifications/tool-cancelled' });
  assert.equal(v.args('close').session, 'one');
  checkPower(v, 'idle');
  press(v, 'power');
  await settle();
  assert.equal(v.calls('connect').length, 1, 'reconnecting waits for session cleanup');
  await v.reply('close');
  assert.equal(v.args('connect').udid, 'abc');
  await v.connect('two');
  await v.image(12);
  assert.deepEqual(v.counts(), [1, 1]);
  const next = v.animate();
  assert.equal(next.session, 'two');
  assert.equal(next.since, 0);
  await v.image(1);
  assert.deepEqual(v.counts(), [2, 2]);
  checkPower(v, 'live');
  await v.send({ method: 'ui/resource-teardown', id: 'end' });
  assert.equal(v.args('close').session, 'two');
  await v.reply('close');
  assert.equal(v.messages.at(-1).id, 'end');
  assert.equal(v.calls('shutdown').length, 0);
  assert.equal(v.frames.size, 0);
});

test('old servers omit dimensions, stale schemas retry only frame requests without bounds', async () => {
  for (const capabilities of [{}, { frameBounds: true }, current]) {
    const v = await mount({ capabilities });
    const first = v.animate();
    if (capabilities.frameBounds) {
      assert.equal(typeof first.width, 'number');
      assert.equal('since' in first, !!capabilities.frameIDs);
      await v.send({ id: v.calls('frame')[0].id, error: { code: -32602, message: 'Invalid params' } });
      v.animate();
    }
    assert.deepEqual(v.args('frame'), { op: 'frame', session: 'one' });
    await v.image();
    v.animate();
    await v.image();
    assert.deepEqual(v.counts(), [1, 1]);
    v.animate();
    await v.reply('frame', { isError: true, content: [{ type: 'text', text: '连接已结束' }] });
    assert.equal(v.elements['#notice'].textContent, '连接已结束');
    checkPower(v, 'idle');
    assert.equal(v.calls('shutdown').length, 0);
    assert.equal(v.frames.size, 0);
  }
});

const edge = (v, name) => v.elements['#' + name].dataset.edge;
const start = (v, name) => parseFloat(v.elements['#' + name].style['--start']);
const press = (v, name) => v.elements['#' + name].onclick();

test('the left rotation icon reflects the right arrow across the 24-unit viewBox', () => {
  const path = name => html.split('<button id="' + name + '"')[1].split('</button>')[0].match(/<path\b[^>]*>/)[0];
  const left = path('rotateLeft'), right = path('rotateRight');
  const arrow = 'M20 4v6h-6M20 10a8.3 8.3 0 1 0-.7 6';
  assert.equal(right.match(/\bd="([^"]+)"/)[1], arrow);
  assert.equal(left.match(/\bd="([^"]+)"/)[1], arrow);
  assert.doesNotMatch(right, /\btransform=/);
  assert.match(left, /\btransform="translate\(24 0\) scale\(-1 1\)"/);
});

test('toolbar and hardware buttons are labelled and send session-scoped commands', async () => {
  const v = await mount();
  assert.equal(v.messages[0].params.appInfo.version, '3.5.0');
  const header = html.match(/<header\b[^>]*>([\s\S]*?)<\/header>/)[1];
  const toolbar = [...header.matchAll(/<button\b[^>]*\bid="([^"]+)"/g)].map(match => match[1]);
  assert.deepEqual(toolbar, ['back', 'home', 'recents', 'mouse', 'stopTest', 'capture', 'rotateLeft', 'rotateRight', 'power']);
  assert.doesNotMatch(html, /id="reconnect"|#reconnect\b/);
  assert.equal(v.elements['#reconnect'], undefined);
  for (const name of [...toolbar, 'volumeUp', 'volumeDown', 'lock']) {
    assert.match(html, new RegExp('<button id="' + name + '"[^>]*aria-label="[^"]+"'));
  }
  assert.equal(v.elements['#lock'].disabled, true);
  v.animate();
  await v.image();
  checkPower(v, 'live');
  for (const button of ['volumeUp', 'volumeDown', 'lock']) {
    assert.equal(v.elements['#' + button].disabled, false);
    press(v, button);
    assert.deepEqual(v.args('button'), { op: 'button', button, session: 'one' });
    await v.reply('button');
  }
  press(v, 'home');
  assert.deepEqual(v.args('home'), { op: 'home', session: 'one' });
  await v.reply('home');
  assert.equal(v.calls('down').length, 0);
  assert.equal(v.calls('shutdown').length, 0);
  press(v, 'power');
  assert.deepEqual(v.args('shutdown'), { op: 'shutdown', session: 'one' });
  checkPower(v, 'busy');
  assert.equal(v.elements['#notice'].textContent, '正在关机…');
  assert.equal(v.elements['#volumeUp'].disabled, true);
  assert.equal(v.elements['#rotateLeft'].disabled, true);
  await v.reply('shutdown', poweredOff);
  checkPower(v, 'off');
  assert.equal(v.elements['#notice'].textContent, '已关机');
  assert.equal(v.calls('close').length, 0);
});

test('first frame, short-side radii and physical buttons match all four orientations', async () => {
  for (const [name, volumeEdges, powerEdges] of [
    ['iPhone Air', ['left', 'top', 'right', 'bottom'], ['right', 'bottom', 'left', 'top']],
    ['iPad Pro (M5)', ['right', 'bottom', 'left', 'top'], ['top', 'right', 'bottom', 'left']],
    ['iPad mini (A17 Pro)', ['top', 'right', 'bottom', 'left'], ['top', 'right', 'bottom', 'left']],
  ]) {
    for (let i = 0; i < 4; i++) {
      const rotation = i * 90, landscape = i % 2 === 1, phone = name.startsWith('iPhone');
      const v = await mount({ name, capabilities: { ...current, rotation } });
      const first = v.animate();
      assert.equal(first.width > first.height, landscape, name + ' first request ' + rotation);
      await v.image(1, first.width, first.height, rotation);
      for (const button of ['volumeUp', 'volumeDown']) assert.equal(edge(v, button), volumeEdges[i]);
      assert.equal(edge(v, 'lock'), powerEdges[i]);
      const upFirst = name.includes('mini') ? i >= 2 : i === 0 || i === 3;
      assert.equal(start(v, 'volumeUp') < start(v, 'volumeDown'), upFirst);
      const short = Math.min(parseFloat(v.canvas.style.width), parseFloat(v.canvas.style.height));
      assert.equal(parseFloat(v.canvas.style.borderRadius), short * (phone ? .157 : .05));
      v.stage.clientWidth = 185;
      v.resize();
      assert.ok(parseFloat(v.elements['#housing'].style.width) <= v.stage.clientWidth - 7);
      assert.ok(parseFloat(v.elements['#housing'].style.height) <= v.stage.clientHeight);
    }
  }
});

test('rotate cancels a drag, discards the old frame and waits for new pixels before accepting input', async () => {
  const v = await mount();
  v.animate();
  await v.image(7, 768, 1664, 0);
  v.animate();
  v.pointer('down');
  await v.reply('down');
  press(v, 'rotateRight');
  assert.deepEqual(v.args('rotate'), { op: 'rotate', session: 'one', direction: 'right' });
  assert.equal(v.calls('cancel').length, 1);
  assert.equal(v.canvas.captured, null);
  assert.ok(v.dot.hidden);
  await v.reply('cancel');
  v.pointer('up');
  press(v, 'rotateLeft');
  assert.equal(v.calls('rotate').length, 1);
  await v.reply('rotate', { structuredContent: { rotation: 90 } });
  await v.image(8, 768, 1664, 0);
  assert.deepEqual(v.counts(), [1, 1], 'old portrait frame was discarded before decoding');
  const request = v.animate();
  assert.ok(request.width > request.height);
  assert.equal(request.since, 0);
  v.pointer('down');
  assert.equal(v.calls('down').length, 1);
  assert.equal(v.calls('up').length, 0);
  await v.image(9, 1664, 768, 90);
  assert.equal(edge(v, 'lock'), 'bottom');
  assert.equal(v.elements['#rotateLeft'].disabled, false);
  v.pointer('down', .25, .75);
  assert.deepEqual(v.args('down'), { op: 'down', session: 'one', x: .25, y: .75 });
  await v.reply('down');
  v.advance(20);
  await v.image(10, 1664, 768, 270);
  assert.equal(v.calls('cancel').length, 2, '180-degree turn also invalidates a drag');
  assert.equal(edge(v, 'lock'), 'top');
  await v.reply('cancel');
  press(v, 'rotateLeft');
  assert.equal(v.args('rotate').direction, 'left');
  await v.reply('rotate', { structuredContent: { rotation: 180 } });
  assert.equal(v.animate().since, 0);
  await v.image(11, 768, 1664, 180);
  assert.equal(edge(v, 'lock'), 'left');
});

test('one turn moves the case and display together, blocking touches until they settle', async () => {
  const v = await mount({ name: 'iPad Pro' });
  v.animate();
  await v.image(1, 680, 986, 0);
  const motions = [];
  for (const element of [v.elements['#housing'], v.canvas]) {
    element.animate = (path, options) => {
      let finish;
      const finished = new Promise(resolve => { finish = resolve; });
      motions.push({ element, path, options, finish });
      return { finished, cancel: finish };
    };
  }
  for (const [angle, start, frame] of [[90, -90, 2], [0, 90, 3]]) {
    v.animate();
    await v.image(frame, angle ? 986 : 680, angle ? 680 : 986, angle);
    const [bezel, display] = motions.splice(0);
    assert.equal(bezel.element, v.elements['#housing']);
    assert.equal(display.element, v.canvas);
    assert.deepEqual(bezel.path, display.path);
    assert.deepEqual(bezel.options, display.options);
    assert.ok(display.path[0].transform.startsWith('rotate(' + start + 'deg)'));
    assert.equal(display.path.at(-1).transform, 'rotate(0deg) scale(1)');
    v.pointer('down');
    assert.equal(v.calls('down').length, 0);
    bezel.finish();
    await settle();
    assert.equal(v.elements['#rotateLeft'].disabled, true);
    display.finish();
    await settle();
    assert.equal(v.elements['#rotateLeft'].disabled, false);
  }
  v.env.matchMedia = () => ({ matches: true });
  v.animate();
  await v.image(4, 986, 680, 270);
  assert.equal(motions.length, 0);
  v.pointer('down');
  assert.equal(v.calls('down').length, 1);
});

test('unchanged image with new rotation still requests fresh pixels', async () => {
  const v = await mount();
  v.animate();
  await v.image(1);
  v.animate();
  await v.reply('frame', { _meta: { unchanged: true, frameID: 1, rotation: 90 } });
  assert.equal(v.elements['#home'].disabled, true);
  assert.equal(v.animate().since, 0);
  await v.image(2, 1664, 768, 90);
  assert.equal(edge(v, 'lock'), 'bottom');
  assert.equal(v.elements['#home'].disabled, false);
});

test('a hardware press releases the current finger and drops pending drag events', async () => {
  const v = await mount({ raw: true });
  v.animate();
  await v.image();
  v.pointer('down');
  v.pointer('move');
  press(v, 'volumeUp');
  assert.equal(v.canvas.captured, null);
  assert.ok(v.dot.hidden);
  assert.ok(v.calls('cancel')[0].id < v.calls('button')[0].id);
  await v.reply('down');
  await v.reply('cancel');
  await v.reply('button');
  v.pointer('up');
  assert.equal(v.calls('move').length, 0);
  assert.equal(v.calls('up').length, 0);
});

test('capture feedback is short-lived and private, command failure leaves the viewer live', async () => {
  const v = await mount();
  const feedback = v.elements['#feedback'];
  v.animate();
  await v.image();
  press(v, 'capture');
  press(v, 'capture');
  assert.equal(v.calls('capture').length, 1);
  assert.deepEqual(v.args('capture'), { op: 'capture', session: 'one' });
  await v.reply('capture', { structuredContent: { path: '/Users/private-name/Pictures/模拟器截屏/test.png' } });
  assert.equal(feedback.hidden, false);
  assert.match(feedback.textContent, /已保存.*模拟器截屏/);
  assert.doesNotMatch(feedback.textContent, /private-name/);
  v.advance(3100);
  assert.ok(feedback.hidden);
  for (const [button, op] of [['capture', 'capture'], ['rotateLeft', 'rotate'], ['volumeUp', 'button']]) {
    press(v, button);
    await v.reply(op, { isError: true, content: [{ type: 'text', text: 'private-name' }] });
    assert.match(feedback.textContent, /失败/);
    assert.doesNotMatch(feedback.textContent, /private-name/);
    assert.equal(v.elements['#' + button].disabled, false);
    assert.equal(v.calls('close').length, 0);
    assert.equal(v.canvas.hidden, false);
    v.animate();
    await v.image(2);
  }
});

test('power cycle waits for verified shutdown and ignores controls from the old session', async () => {
  const v = await mount();
  v.animate();
  await v.image();
  press(v, 'capture');
  press(v, 'rotateLeft');
  press(v, 'power');
  press(v, 'power');
  checkPower(v, 'busy');
  assert.equal(v.calls('shutdown').length, 1);
  assert.equal(v.calls('connect').length, 1);
  await v.reply('shutdown', poweredOff);
  checkPower(v, 'off');
  v.hide(true);
  v.hide(false);
  v.advance(500);
  assert.equal(v.calls('connect').length, 1);
  press(v, 'power');
  press(v, 'power');
  await settle();
  checkPower(v, 'busy');
  assert.equal(v.elements['#notice'].textContent, '正在开机…');
  assert.equal(v.calls('connect').length, 2);
  assert.equal(v.args('connect').udid, 'abc');
  await v.connect('two');
  await v.reply('rotate', { structuredContent: { rotation: 270 } });
  await v.reply('capture', { structuredContent: { path: '/tmp/old.png' } });
  const frame = v.animate();
  assert.ok(frame.width < frame.height);
  await v.image();
  assert.equal(edge(v, 'lock'), 'right');
  assert.equal(v.elements['#feedback'].hidden, true);
});

test('power requires a visible frame and drops delayed frames and touches during shutdown', async () => {
  const v = await mount();
  checkPower(v, 'busy');
  press(v, 'power');
  assert.equal(v.calls('shutdown').length, 0);
  v.animate();
  await v.image();
  v.animate();
  v.pointer('down');
  press(v, 'power');
  assert.equal(v.calls('cancel').length, 1);
  assert.equal(v.dot.hidden, true);
  await v.reply('down');
  await v.reply('cancel');
  await v.image(2);
  await v.reply('shutdown', poweredOff);
  assert.deepEqual(v.counts(), [1, 1]);
  checkPower(v, 'off');
  assert.equal(v.frames.size, 0);
});

test('failed, timed out or mismatched shutdown cannot announce success or automatically reboot', async () => {
  for (const result of [
    { isError: true }, { structuredContent: { udid: 'abc', state: 'Booted' } },
    { structuredContent: { udid: 'wrong', state: 'Shutdown' } }, null,
  ]) {
    const v = await mount();
    v.animate();
    await v.image();
    press(v, 'power');
    if (!result) v.advance(60000);
    await v.reply('shutdown', result || poweredOff);
    checkPower(v, 'idle');
    assert.match(v.elements['#notice'].textContent, /无法确认关机/);
    assert.equal(v.calls('connect').length, 1);
    assert.equal(v.args('close').session, 'one');
    await v.reply('close');
    press(v, 'power');
    await settle();
    assert.equal(v.args('connect').udid, 'abc');
    assert.equal(v.calls('connect').length, 2);
  }
});

const tablet = { udid: 'def', name: 'iPad', os: 'iOS 27.2', state: 'Booted' };
const real = { udid: '12345678-1234567890123456', name: 'QA Phone', os: 'iOS 27.3', kind: 'physical', state: 'Paired' };
const tabAt = (v, index) => v.elements['#tabs'].children[index].children;
async function choose(v, device) {
  v.elements['#add'].onclick();
  await v.reply('devices', { structuredContent: { devices: [device] } });
  v.elements['#list'].children.at(-1).onclick();
  await settle();
}
async function finishConnect(v, device, session = 'two') {
  await v.reply('connect', { structuredContent: device, _meta: { ...current, session } });
  assert.equal(v.animate().session, session);
  await v.image();
}

test('switching keeps sessions, cancels touches and isolates late frames and tab close', async () => {
  const v = await mount();
  v.animate(); await v.image();
  v.animate();
  const stale = v.calls('frame').at(-1).id;
  v.pointer('down');
  await choose(v, tablet);
  assert.equal(v.args('cancel').session, 'one');
  assert.equal(v.args('pause').session, 'one');
  assert.equal(v.args('connect').udid, tablet.udid);
  await finishConnect(v, tablet);
  await v.send({ id: stale, result: { _meta: { jpeg: 'AQID', width: 100, height: 200 } } });
  assert.deepEqual(v.counts(), [2, 2]);
  tabAt(v, 0)[0].onclick();
  assert.equal(v.animate().session, 'one');
  await v.image();
  assert.equal(v.calls('connect').length, 2);
  tabAt(v, 0)[1].onclick();
  assert.equal(v.args('close').session, 'one');
  assert.equal(v.animate().session, 'two');
  await v.image();
  tabAt(v, 0)[1].onclick();
  assert.equal(v.args('close').session, 'two');
  assert.equal(v.calls('shutdown').length, 0);
  assert.equal(v.elements['#picker'].hidden, false);
  assert.equal(v.elements['#tabs'].children.length, 0);
});

test('closing during boot releases late connections, closing background tabs leaves foreground intact', async () => {
  const v = await mount();
  v.animate(); await v.image();
  await choose(v, tablet);
  tabAt(v, 0)[0].onclick();
  tabAt(v, 1)[1].onclick();
  await v.reply('connect', { structuredContent: tablet, _meta: { ...current, session: 'late' } });
  assert.equal(v.args('close').session, 'late');
  assert.equal(v.animate().session, 'one');
  await v.image();
  checkPower(v, 'live');
  await choose(v, tablet);
  await finishConnect(v, tablet);
  tabAt(v, 0)[1].onclick();
  assert.equal(v.args('close').session, 'one');
  assert.equal(v.animate().session, 'two');
  assert.equal(v.calls('shutdown').length, 0);
});

test('a delayed power confirmation stays with the tab that requested it', async () => {
  const v = await mount();
  v.animate(); await v.image();
  await choose(v, tablet);
  await finishConnect(v, tablet);
  press(v, 'power');
  tabAt(v, 0)[0].onclick();
  v.animate(); await v.image();
  await v.reply('shutdown', { structuredContent: { udid: tablet.udid, state: 'Shutdown' } });
  checkPower(v, 'live');
  tabAt(v, 1)[0].onclick();
  checkPower(v, 'off');
  assert.equal(v.calls('connect').length, 2);
});

test('physical mirror suppresses HID, shows XCUITest progress and disconnects without powering off', async () => {
  const v = await mount();
  v.animate(); await v.image();
  await choose(v, real);
  await finishConnect(v, real);
  assert.equal(v.elements['#power'].title, '断开真机镜像');
  for (const key of ['lock', 'home', 'rotateLeft']) assert.equal(v.elements['#' + key].disabled, true);
  v.pointer('down');
  assert.equal(v.calls('down').length, 0);
  v.animate();
  await v.reply('frame', { _meta: { frameID: 1, unchanged: true, testing: true } });
  assert.equal(v.elements['#os'].textContent, '真机测试中');
  press(v, 'power');
  assert.equal(v.args('close').session, 'two');
  assert.equal(v.calls('shutdown').length, 0);
  assert.equal(v.animate().session, 'one');
});

test('physical tests update on unchanged frames, stop only the displayed run and leave the mirror connected', async () => {
  const v = await mount();
  v.animate(); await v.image();
  await choose(v, real);
  await finishConnect(v, real);
  const stop = v.elements['#stopTest'], mouse = v.elements['#mouse'];
  const tick = async meta => {
    v.animate();
    await v.reply('frame', { _meta: { frameID: 1, unchanged: true, stream: 'snapshot', ...meta } });
  };
  const progress = (id, step) => tick({ testing: true, testProgress: { id, step, total: 3, seconds: 9 } });
  await progress('first', 0);
  assert.equal(v.elements['#os'].textContent, '准备测试 · 9s');
  assert.equal(mouse.hidden, true);
  assert.equal(stop.hidden, false);
  await progress('first', 2);
  assert.equal(v.elements['#os'].textContent, '测试 2/3 · 9s');
  stop.onclick(); stop.onclick();
  assert.deepEqual(v.args('stopTest'), { op: 'stopTest', session: 'two', testID: 'first' });
  assert.equal(v.calls('stopTest').length, 1);
  assert.equal(stop.disabled, true);
  await progress('second', 1);
  await v.reply('stopTest', { isError: true, content: [{ type: 'text', text: '过期' }] });
  assert.equal(stop.disabled, false);
  const testResult = { id: 'second', message: '真机测试通过 · 共 3 步' };
  await tick({ testResult });
  assert.equal(v.elements['#feedback'].textContent, testResult.message);
  assert.equal(stop.hidden, true);
  assert.equal(mouse.hidden, false);
  assert.equal(v.calls('close').length, 0);
  v.advance(3100);
  await tick({ testResult });
  assert.equal(v.elements['#feedback'].hidden, true);
});

test('teardown releases parked and active sessions', async () => {
  const v = await mount();
  v.animate(); await v.image();
  await choose(v, tablet);
  await finishConnect(v, tablet);
  await v.send({ method: 'ui/resource-teardown', id: 'end' });
  assert.deepEqual(v.calls('close').map(call => call.params.arguments.session).sort(), ['one', 'two']);
  for (const call of v.calls('close')) await v.send({ id: call.id, result: {} });
  assert.equal(v.messages.at(-1).id, 'end');
});

test('after idle reaping a tab checks system state before reconnecting', async () => {
  const v = await mount();
  v.animate(); await v.image();
  await choose(v, tablet);
  await finishConnect(v, tablet);
  v.advance(121000);
  tabAt(v, 0)[0].onclick();
  await v.reply('close');
  await v.reply('devices', { structuredContent: { devices: [{ udid: 'abc', state: 'Shutdown' }] } });
  checkPower(v, 'off');
  assert.equal(v.calls('connect').length, 2);
  assert.equal(v.calls('shutdown').length, 0);
});

async function usbMirror() {
  const v = await mount();
  v.animate(); await v.image();
  await choose(v, real);
  await finishConnect(v, real);
  assert.equal(v.elements['#mouse'].disabled, true);
  v.animate();
  await v.reply('frame', { _meta: { frameID: 1, unchanged: true, stream: 'usb', mouse: false } });
  assert.equal(v.elements['#os'].textContent, 'USB 实时');
  press(v, 'mouse');
  assert.deepEqual(v.args('mouseStart'), { op: 'mouseStart', session: 'two' });
  assert.equal(v.elements['#mouse'].disabled, true);
  await v.reply('mouseStart', { structuredContent: { ok: true } });
  assert.equal(v.elements['#mouse']['aria-pressed'], 'true');
  return v;
}

test('USB gestures send one normalized stroke on release, with no simulator HID or accidental repeats', async () => {
  const v = await usbMirror();
  v.pointer('down'); v.pointer('up');
  assert.deepEqual(v.args('stroke'), { op: 'stroke', session: 'two', x: .5, y: .5, ex: .5, ey: .5, duration: .05 });
  v.pointer('down'); v.pointer('up');
  assert.equal(v.calls('stroke').length, 1);
  await v.reply('stroke', { structuredContent: { ok: true } });
  v.pointer('down', .25, .75);
  v.pointer('move', .25, .45);
  v.advance(180);
  assert.equal(v.calls('stroke').length, 1);
  v.pointer('up', .75, .125);
  assert.deepEqual(v.args('stroke'), { op: 'stroke', session: 'two', x: .25, y: .75, ex: .75, ey: .125, duration: .18 });
  for (const op of ['down', 'move', 'up']) assert.equal(v.calls(op).length, 0);
  await v.reply('stroke');
  press(v, 'mouse');
  await v.reply('mouseStop', { structuredContent: { ok: true } });
  assert.equal(v.elements['#mouse']['aria-pressed'], 'false');
  v.pointer('down'); v.pointer('up');
  assert.equal(v.calls('stroke').length, 2);
});

test('USB wheel merges motion and never turns a tiny scroll into a tap', async () => {
  const v = await usbMirror();
  const { width, height, left, top } = v.canvas.getBoundingClientRect();
  const wheel = deltaY => v.events.wheel({ type: 'wheel', clientX: left + width / 2, clientY: top + height / 2,
                                          deltaX: 0, deltaY, deltaMode: 0, preventDefault() {} });
  wheel(1);
  v.advance(75);
  assert.equal(v.calls('stroke').length, 0);
  wheel(height / 8); v.advance(24); wheel(height / 8); v.advance(60);
  assert.equal(v.calls('stroke').length, 1);
  assert.equal(v.args('stroke').ey, .25);
});

test('USB control is cancelled on switch and disabled on loss of video', async () => {
  const v = await usbMirror();
  v.pointer('down');
  tabAt(v, 0)[0].onclick();
  v.pointer('up');
  assert.equal(v.calls('stroke').length, 0);
  assert.equal(v.args('pause').session, 'two');
  v.animate(); await v.image();
  tabAt(v, 1)[0].onclick();
  v.advance(20);
  await v.reply('frame', { _meta: { frameID: 2, jpeg: 'AQID', stream: 'snapshot', mouse: false } });
  assert.equal(v.elements['#os'].textContent, '低速预览');
  assert.equal(v.elements['#mouse'].disabled, true);
  v.pointer('down'); v.pointer('up');
  assert.equal(v.calls('stroke').length, 0);
});

test('failure starting mouse control leaves the USB video and retry available', async () => {
  const v = await usbMirror();
  press(v, 'mouse');
  await v.reply('mouseStop', { structuredContent: { ok: true } });
  press(v, 'mouse');
  await v.reply('mouseStart', { isError: true, content: [{type: 'text', text: '请先解锁手机。'}] });
  assert.equal(v.elements['#feedback'].textContent, '请先解锁手机。');
  assert.equal(v.elements['#mouse'].disabled, false);
  assert.equal(v.calls('close').length, 0);
  assert.equal(v.env.document.body.dataset.state, 'live');
});

test('Android AVDs share iOS tabs while navigation keys and fallback preview stay local', async () => {
  const v = await mount();
  v.animate(); await v.image();
  const android = { udid: 'android:Pixel_API_35', kind: 'android', state: 'Booted', name: 'Pixel', os: 'Android 15' };
  v.elements['#add'].onclick();
  await v.reply('devices', { structuredContent: { devices: [
    android, { ...android, name: 'Missing', udid: 'android:missing', state: 'MissingImage' }, tablet,
  ] } });
  v.elements['#search'].value = '安卓';
  v.elements['#search'].oninput();
  const [section, phone, missing] = v.elements['#list'].children;
  assert.equal(section.textContent, 'Android 模拟器');
  assert.equal(missing.disabled, true);
  assert.equal(missing.children[0].textContent, '缺少系统镜像');
  phone.onclick(); await settle();
  assert.equal(v.args('connect').udid, android.udid);
  await finishConnect(v, android);
  assert.equal(v.env.document.body.dataset.android, 'true');
  assert.equal(v.canvas.ariaLabel, 'Android 模拟器屏幕');
  assert.equal(tabAt(v, 1)[0].textContent, 'Android · Pixel');
  for (const button of ['back', 'recents']) {
    assert.equal(v.elements['#' + button].disabled, false);
    press(v, button);
    assert.deepEqual(v.args('button'), { op: 'button', session: 'two', button });
    await v.reply('button', { structuredContent: { ok: true } });
  }
  v.animate();
  const before = v.calls('frame').length;
  await v.reply('frame', { _meta: { unchanged: true, frameID: 1, stream: 'grpc', streaming: true } });
  assert.equal(v.frames.size, 0);
  v.advance(17);
  assert.equal(v.calls('frame').length, before + 1);
  await v.reply('frame', { _meta: { unchanged: true, frameID: 1, stream: 'adb' } });
  assert.equal(v.frames.size, 1);
  assert.equal(v.elements['#os'].textContent, 'ADB 低速预览');
  v.pointer('down');
  assert.equal(v.args('down').session, 'two');
  tabAt(v, 0)[0].onclick();
  assert.equal(v.args('cancel').session, 'two');
  assert.equal(v.env.document.body.dataset.android, 'false');
  v.animate(); await v.image();
  assert.equal(v.elements['#back'].disabled, true);
  tabAt(v, 1)[1].onclick();
  assert.equal(v.args('close').session, 'two');
  assert.equal(v.calls('shutdown').length, 0);
});
