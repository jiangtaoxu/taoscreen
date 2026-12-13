import assert from 'node:assert/strict';
import test from 'node:test';
import { randomUUID, createHash } from 'node:crypto';
import { mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Account } from '../src/account.mjs';
import { NativeInput } from '../src/native-input.mjs';
import { IncomingFileBatch, OutgoingFiles, fileParts } from '../src/file-transfer.mjs';
import { dimensions, keyboardPacket, presets, serverOrigin, videoPoint, windowsInput } from '../src/wire.mjs';
import { ClipboardBridge, pasteText } from '../src/ui/clipboard.mjs';

test('credentials only go to HTTPS and the debug loopback is explicit', () => {
  assert.equal(serverOrigin(' https://example.test:8443/ '), 'https://example.test:8443');
  assert.equal(serverOrigin('http://127.0.0.1:28080', true), 'http://127.0.0.1:28080');
  for (const invalid of ['http://example.test', 'http://localhost:28080', 'https://user@example.test', 'https://example.test/path', 'https://example.test/?token=x']) {
    assert.throws(() => serverOrigin(invalid, true));
  }
});

test('Mac keycodes and modifier-only Command+V translate to Windows', () => {
  assert.deepEqual(windowsInput({ kind: 'key', key: 9, flags: 0x100000, down: true }), {
    kind: 'key', vk: 86, down: true, extended: false, modifiers: 1
  });
  assert.equal(keyboardPacket({ code: 'KeyC', ctrlKey: true }, true).flags, 0x100000);
  const right = keyboardPacket({ code: 'ControlRight', ctrlKey: true }, true);
  assert.deepEqual(windowsInput(right), { kind: 'key', vk: 163, down: true, extended: true, modifiers: 1 });
  assert.equal(windowsInput({ kind: 'move', x: 0.4, y: 1.01 }), null);
  assert.equal(windowsInput({ kind: 'scroll', dx: Infinity, dy: 0 }), null);
  assert.equal(windowsInput({ kind: 'clipboard', text: '汉'.repeat(5500) }), null);
});

test('five presets respect capture size and Mac wire constraints', () => {
  for (const name of Object.keys(presets)) {
    const { edge } = presets[name];
    const { width, height } = dimensions(3440, 1440, name);
    assert(width <= edge && height <= edge && width * height <= edge * edge * 9 / 16);
    assert(width % 2 === 0 && height % 2 === 0);
  }
  assert.deepEqual(dimensions(970, 593, 'standard'), { width: 970, height: 592 });
  const video = { videoWidth: 1920, videoHeight: 1080, getBoundingClientRect: () => ({ left: 20, top: 10, width: 1000, height: 1000 }) };
  assert.deepEqual(videoPoint(video, 520, 510), { x: 0.5, y: 0.5 });
});

test('sign-in verifies TaoScreen before sending credentials and rotates refreshed tokens once', async () => {
  const deviceId = randomUUID();
  const calls = [];
  const tokens = { access_token: 'a'.repeat(43), refresh_token: 'b'.repeat(43), access_expires_at: new Date(Date.now() + 60_000).toISOString() };
  const account = new Account({ origin: 'https://example.test', deviceId, deviceName: 'Windows lab', save() {}, emit() {},
    transport: async (url, options) => {
      const route = new URL(url).pathname;
      calls.push(route);
      assert.equal(options.redirect, 'error');
      if (route === '/health/ready') return Response.json({ service: 'taoscreen', status: 'ready' });
      if (route === '/v1/auth/providers') return Response.json({ password_login: true });
      if (route === '/v1/auth/login') {
        assert.equal(JSON.parse(options.body).device_id, deviceId);
        return Response.json({ ...tokens, device_id: deviceId, email: 'lab@example.test' });
      }
      assert.equal(route, '/v1/auth/refresh');
      return Response.json({ ...tokens, access_token: 'c'.repeat(43) });
    }
  });
  await account.login('lab@example.test', 'test-password');
  account.session.expires = 0;
  assert.deepEqual(await Promise.all([account.token(), account.token()]), ['c'.repeat(43), 'c'.repeat(43)]);
  assert.deepEqual(calls, ['/health/ready', '/v1/auth/providers', '/v1/auth/login', '/v1/auth/refresh']);
});

test('a wrong service identity does not receive account credentials', async () => {
  const account = new Account({ origin: 'https://example.test', deviceId: randomUUID(), save() {}, emit() {},
    transport: async (url, options) => {
      assert.match(url, /\/health\/ready$/);
      assert.equal(options.body, undefined);
      return Response.json({ service: 'other', status: 'ready' });
    }
  });
  await assert.rejects(account.login('lab@example.test', 'test-password'), /TaoScreen/);
});

test('text entry emits the Mac-compatible ordered sequence and watcher stops immediately', async () => {
  const packets = [];
  const send = value => { packets.push(value); return true; };
  assert(pasteText('TaoScreen 测试', send));
  assert.deepEqual(packets.map(value => value.kind), ['release', 'clipboard', 'key', 'key']);
  let reads = 0;
  const api = { 'clipboard-read': async () => { reads++; return 'local file'; } };
  const viewer = new ClipboardBridge({ api, host: false, allowed: () => true, send });
  viewer.watch(true);
  await viewer.receive({ kind: 'desktop-clipboard.v1', action: 'status', revision: 0 });
  await viewer.receive({ kind: 'desktop-clipboard.v1', action: 'ready', revision: 0 });
  assert(viewer.watching);
  viewer.watch(false);
  await viewer.poll();
  assert.equal(reads, 1);
  assert.equal(packets.at(-1).enabled, false);
  viewer.close();
});

test('Windows inserts Mac transient text without changing the remote clipboard', () => {
  const output = [];
  const input = new NativeInput();
  input.active = true;
  input.write = packet => output.push(packet);
  const text = 'TaoScreen 测试🙂';
  pasteText(text, packet => { input.receive(packet, false); return true; });
  input.receive({ kind: 'clipboard', text: '不应同步' }, false);
  input.receive({ kind: 'clipboard', text: '已授权同步' }, true);
  assert.deepEqual(output, [
    { kind: 'release' }, { kind: 'text', text }, { kind: 'clipboard', text: '已授权同步' }
  ]);
  input.receive({ kind: 'clipboard', text: '断线前', transient: true }, false);
  input.stop();
  input.active = true;
  input.receive({ kind: 'key', key: 9, flags: 0x100000, down: true }, false);
  assert.equal(output.at(-1).kind, 'key');
});

test('Windows applies the Mac clipboard snapshot sent before the ready acknowledgement', async () => {
  const writes = [];
  const api = { 'clipboard-read': async () => '旧值', 'clipboard-write': async text => { writes.push(text); return true; } };
  const viewer = new ClipboardBridge({ api, host: false, allowed: () => true, send: () => true });
  viewer.watch(true);
  const receive = (action, revision, text) => viewer.receive({ kind: 'desktop-clipboard.v1', action, revision, text });
  await receive('status', 0);
  await receive('changed', 1, '初始剪贴板');
  await receive('ready', 1);
  assert.deepEqual(writes, ['初始剪贴板']);
  assert.equal(viewer.watching, true);
  viewer.close();
});

test('Mac file batch is saved only after ordered SHA-256 verification', async t => {
  const root = await mkdtemp(join(tmpdir(), 'taoscreen-files-'));
  const batch = new IncomingFileBatch(root);
  t.after(async () => { await batch.close(); await rm(root, { recursive: true, force: true }); });
  const id = randomUUID();
  const value = Buffer.from('TaoScreen 测试');
  const digest = createHash('sha256').update(value).digest('hex');
  const send = (kind, sequence, fields) => batch.receive({ kind, sequence, id, ...fields });
  for (const unsafe of ['../system.ini', 'C:/Windows/foo', 'CON.txt', 'folder/aux', 'a\\b', '.']) assert.equal(fileParts(unsafe), null);
  await send('begin', 1, { count: 2, bytes: value.length });
  await send('directory', 2, { path: '资料', bytes: 0 });
  await send('file', 3, { path: '资料/测试.txt', bytes: value.length });
  await send('chunk', 4, { offset: 0, data: value.toString('base64') });
  assert.match((await readdir(root))[0], /^\.partial-/);
  await send('endFile', 5, { digest });
  const folder = await send('finish', 6);
  assert.deepEqual(await readFile(join(folder, '资料', '测试.txt')), value);
  assert.match((await readdir(root))[0], /^接收-/);
});

test('outgoing file stream hashes exactly the bytes sent', async t => {
  const root = await mkdtemp(join(tmpdir(), 'taoscreen-send-'));
  const value = Buffer.alloc(20_001, 0x26);
  const path = join(root, '测试.txt');
  await writeFile(path, value);
  const sender = new OutgoingFiles();
  const info = await sender.select([path]);
  t.after(async () => { await sender.close(info.id); await rm(root, { recursive: true, force: true }); });
  await assert.rejects(sender.next(info.id, 0, 2), /顺序/);
  const a = await sender.next(info.id, 0, 0);
  const b = await sender.next(info.id, 0, a.length);
  const result = await sender.next(info.id, 0, a.length + b.length);
  assert.equal(result.digest, createHash('sha256').update(value).digest('hex'));
  assert.deepEqual(Buffer.concat([Buffer.from(a.data, 'base64'), Buffer.from(b.data, 'base64')]), value);
});
