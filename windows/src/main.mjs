import { app, BrowserWindow, clipboard, desktopCapturer, dialog, ipcMain, nativeTheme, powerMonitor, protocol, safeStorage, screen, session, shell } from 'electron';
import { randomUUID } from 'node:crypto';
import { mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { readFile } from 'node:fs/promises';
import { hostname } from 'node:os';
import { extname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { Account } from './account.mjs';
import { NativeInput } from './native-input.mjs';
import { IncomingFileBatch, OutgoingFiles } from './file-transfer.mjs';
import { officialServer, serverOrigin, uuid, validText } from './wire.mjs';

const here = fileURLToPath(new URL('.', import.meta.url));
const trustedPage = 'taoscreen-app://local/index.html';
protocol.registerSchemesAsPrivileged([{ scheme: 'taoscreen-app', privileges: { standard: true, secure: true, supportFetchAPI: true } }]);
const allowLocalHTTP = !app.isPackaged && process.argv.includes('--allow-local-http');
let win, account, input, pendingShare, startingShare, activeShare;
let locked = false;
const incomingFiles = new Map();
const outgoingFiles = new OutgoingFiles();

function emit(type, value) {
  if (win && !win.isDestroyed()) win.webContents.send('tao:event', { type, value });
}

function stopShare(reason) {
  const share = activeShare ?? startingShare ?? pendingShare;
  pendingShare = null;
  startingShare = null;
  activeShare = null;
  input?.stop();
  if (reason && share) emit('share-ended', { id: share.id, reason });
}

function mainFrame(frame) {
  const top = win?.webContents.mainFrame;
  return frame && top && frame.processId === top.processId && frame.routingId === top.routingId && frame.url === trustedPage;
}

function installAssets() {
  const assets = new Set(['index.html', 'style.css', 'icon.png', 'google.png', 'github.svg', 'app.mjs', 'rtc.mjs', 'clipboard.mjs', 'audio.mjs', 'pcm-worklet.js', 'files.mjs']);
  const types = { '.html': 'text/html; charset=utf-8', '.css': 'text/css', '.mjs': 'text/javascript', '.js': 'text/javascript', '.svg': 'image/svg+xml', '.png': 'image/png' };
  protocol.handle('taoscreen-app', async request => {
    const url = new URL(request.url);
    const name = url.pathname.slice(1);
    if (url.hostname !== 'local' || url.search || url.hash || request.method !== 'GET') return new Response(null, { status: 404 });
    const path = name === 'wire.mjs' ? join(here, name) : assets.has(name) ? join(here, 'ui', name) : null;
    if (!path) return new Response(null, { status: 404 });
    return new Response(await readFile(path), { headers: { 'Content-Type': types[extname(name)], 'X-Content-Type-Options': 'nosniff' } });
  });
}

function storeFile() { return join(app.getPath('userData'), 'settings.json'); }

function readSettings() {
  try {
    const data = JSON.parse(readFileSync(storeFile(), 'utf8'));
    const origin = serverOrigin(data.origin, allowLocalHTTP);
    const session = data.secret && safeStorage.isEncryptionAvailable()
      ? JSON.parse(safeStorage.decryptString(Buffer.from(data.secret, 'base64'))) : null;
    if (!uuid.test(data.deviceId)) throw new Error('设备 ID 无效。');
    return { origin, deviceId: data.deviceId, session };
  } catch {
    return { origin: officialServer, deviceId: randomUUID(), session: null };
  }
}

function installCaptureHandler() {
  const appSession = session.defaultSession;
  const allowed = (permission, frameURL) => permission === 'display-capture' &&
    [trustedPage, 'taoscreen-app://local', 'taoscreen-app://local/'].includes(frameURL) && Boolean(pendingShare || startingShare || activeShare) && !locked;
  appSession.setPermissionCheckHandler((webContents, permission, origin, details) => webContents === win?.webContents &&
    mainFrame(webContents.mainFrame) && allowed(permission, details.requestingUrl || origin));
  appSession.setPermissionRequestHandler((webContents, permission, callback, details) => {
    callback(webContents === win?.webContents && details.isMainFrame && allowed(permission, details.requestingUrl));
  });
  appSession.setDisplayMediaRequestHandler(async (request, callback) => {
    const grant = pendingShare;
    if (!grant || locked || !mainFrame(request.frame) || !request.userGesture || Date.now() > grant.expiry) return callback(null);
    pendingShare = null;
    startingShare = grant;
    try {
      const sources = await desktopCapturer.getSources({ types: ['screen'], thumbnailSize: { width: 0, height: 0 } });
      const source = sources.find(item => item.id === grant.source);
      if (!source || startingShare !== grant || activeShare || locked || !mainFrame(request.frame)) return callback(null);
      activeShare = grant;
      if (grant.control) input.start(grant.bounds);
      callback({ video: source, ...(request.audioRequested && grant.audio ? { audio: 'loopback' } : {}) });
    } catch {
      if (startingShare === grant) stopShare();
      callback(null);
    } finally {
      if (startingShare === grant) startingShare = null;
    }
  });
}

function installIPC() {
  const handle = (name, action) => ipcMain.handle(`tao:${name}`, async (event, ...args) => {
    if (!mainFrame(event.senderFrame)) throw new Error('来源无效。');
    return action(...args);
  });
  const receive = (name, action) => ipcMain.on(`tao:${name}`, (event, ...args) => {
    if (mainFrame(event.senderFrame)) action(...args);
  });
  handle('summary', () => account.summary);
  handle('providers', () => account.inspect());
  handle('server', origin => account.changeOrigin(origin));
  handle('login', (email, password) => account.login(email, password));
  handle('oauth', async provider => shell.openExternal(await account.startOAuth(provider)));
  handle('logout', async () => { stopShare(); return account.logout(); });
  handle('peers', () => account.peers());
  handle('configuration', () => account.configuration());
  handle('online', host => { if (typeof host !== 'boolean') throw new Error('设备角色无效。'); account.start(host); });
  handle('signal', value => account.send(value));
  handle('displays', async () => {
    const sources = await desktopCapturer.getSources({ types: ['screen'], thumbnailSize: { width: 0, height: 0 } });
    return sources.map(source => ({ id: source.id, name: source.name }));
  });
  handle('arm-share', async (id, source, options) => {
    if (!uuid.test(id)) throw new Error('共享会话无效。');
    if (locked || startingShare || activeShare || (pendingShare && Date.now() < pendingShare.expiry) || !account.session) throw new Error('当前不能开启共享。');
    const sources = await desktopCapturer.getSources({ types: ['screen'], thumbnailSize: { width: 0, height: 0 } });
    const target = sources.find(item => item.id === source);
    if (!target) throw new Error('所选显示器已离线。');
    const display = screen.getAllDisplays().find(item => String(item.id) === target.display_id);
    if (options?.control === true && (!display || process.platform !== 'win32')) throw new Error('无法安全确定所选显示器的键鼠坐标。');
    if (locked || startingShare || activeShare || (pendingShare && Date.now() < pendingShare.expiry) || !account.session) throw new Error('当前不能开启共享。');
    pendingShare = {
      id, source, control: options?.control === true, audio: options?.audio === true, clipboard: options?.clipboard === true, files: options?.files === true,
      bounds: display ? screen.dipToScreenRect(null, display.bounds) : null,
      display: display?.id, expiry: Date.now() + 4500
    };
  });
  handle('stop-share', id => {
    if ((activeShare ?? startingShare ?? pendingShare)?.id === id) stopShare();
  });
  receive('input', value => {
    if (!locked && activeShare?.control) input.receive(value, activeShare.clipboard);
  });
  handle('clipboard-read', () => {
    const text = clipboard.readText();
    return validText(text) ? text : null;
  });
  handle('clipboard-write', (text, host) => {
    if (locked || !validText(text) || (host && !activeShare?.clipboard)) return false;
    clipboard.writeText(text);
    return true;
  });
  handle('pick-files', async () => {
    const picked = await dialog.showOpenDialog(win, { properties: ['openFile', 'multiSelections'] });
    return picked.canceled ? null : outgoingFiles.select(picked.filePaths);
  });
  handle('read-file', (id, index, offset) => outgoingFiles.next(id, index, offset));
  handle('close-file', id => outgoingFiles.close(id));
  handle('receive-file', (sessionId, host, packet) => {
    if (!uuid.test(sessionId) || (host && (activeShare?.id !== sessionId || !activeShare.files || locked)) || !account.session) throw new Error('当前会话未授权接收文件。');
    const current = incomingFiles.get(sessionId) ?? { batch: new IncomingFileBatch(join(app.getPath('downloads'), 'TaoScreen')), queue: Promise.resolve() };
    if (incomingFiles.size >= 8 && !incomingFiles.has(sessionId)) throw new Error('接收文件的会话过多。');
    incomingFiles.set(sessionId, current);
    current.queue = current.queue.then(async () => {
      if (current.closed) throw new Error('文件会话已断开。');
      try {
        const folder = await current.batch.receive(packet);
        if (folder) {
          await current.batch.close();
          return { complete: true };
        }
        return { complete: false };
      } catch (error) {
        if (!current.batch.id || current.batch.id === packet?.id) await current.batch.close();
        throw error;
      }
    });
    const result = current.queue;
    current.queue = result.catch(() => {});
    return result;
  });
  handle('close-receiver', async sessionId => {
    const current = incomingFiles.get(sessionId);
    if (!current) return;
    current.closed = true;
    await current.queue;
    incomingFiles.delete(sessionId);
    await current.batch.close();
  });
  handle('toggle-fullscreen', () => win.setFullScreen(!win.isFullScreen()));
  handle('theme', theme => {
    if (['system', 'light', 'dark'].includes(theme)) nativeTheme.themeSource = theme;
  });
}

async function handleOAuth(argv) {
  const callback = argv.find(value => value.startsWith('taoscreen://auth/callback?'));
  if (!callback || !account) return;
  try { await account.finishOAuth(callback); }
  catch (error) { emit('error', error.message); }
}

if (!app.requestSingleInstanceLock()) app.quit();
else {
  app.on('second-instance', (_event, argv) => {
    if (win?.isMinimized()) win.restore();
    win?.focus();
    handleOAuth(argv);
  });
  app.on('window-all-closed', () => app.quit());
  app.on('before-quit', () => { account?.stop(); input?.close(); });
  app.whenReady().then(() => {
    mkdirSync(app.getPath('userData'), { recursive: true });
    const data = readSettings();
    const save = (origin, tokens) => {
      const value = { origin, deviceId: data.deviceId };
      if (tokens && safeStorage.isEncryptionAvailable()) value.secret = safeStorage.encryptString(JSON.stringify(tokens)).toString('base64');
      const path = storeFile();
      writeFileSync(path + '.tmp', JSON.stringify(value), { mode: 0o600 });
      renameSync(path + '.tmp', path);
    };
    account = new Account({ ...data, deviceName: `Windows · ${hostname()}`.slice(0, 64), save, emit, allowLocalHTTP });
    input = new NativeInput(join(here, '..', 'native', 'NativeInput.cs'), stopShare);
    if (process.platform === 'win32') {
      if (process.defaultApp && process.argv[1]) app.setAsDefaultProtocolClient('taoscreen', process.execPath, [join(here, '..')]);
      else app.setAsDefaultProtocolClient('taoscreen');
    }
    installIPC();
    installAssets();
    installCaptureHandler();
    win = new BrowserWindow({ width: 1080, height: 760, minWidth: 780, minHeight: 580, title: 'TaoScreen 涛子远程桌面',
      icon: join(here, 'ui', 'icon.png'), autoHideMenuBar: true,
      webPreferences: { preload: join(here, 'preload.cjs'), sandbox: true, contextIsolation: true, nodeIntegration: false }
    });
    win.removeMenu();
    win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
    win.webContents.on('will-navigate', event => event.preventDefault());
    win.webContents.on('render-process-gone', () => { stopShare(); account.stop(); });
    win.on('blur', () => emit('window-blur', null));
    win.on('closed', () => { win = null; stopShare(); });
    screen.on('display-removed', (_event, display) => {
      if (activeShare?.display === display.id) stopShare('所选显示器已离线。');
    });
    screen.on('display-metrics-changed', (_event, display) => {
      if (activeShare?.display === display.id && activeShare.control) input.start(screen.dipToScreenRect(null, display.bounds));
    });
    const suspend = () => { locked = true; stopShare('Windows 会话已锁定或休眠。'); };
    const resume = () => { locked = false; };
    powerMonitor.on('lock-screen', suspend);
    powerMonitor.on('unlock-screen', resume);
    powerMonitor.on('suspend', suspend);
    powerMonitor.on('resume', resume);
    win.loadURL(trustedPage).catch(error => dialog.showErrorBox('TaoScreen', error.message));
  }).catch(error => dialog.showErrorBox('TaoScreen', error.message));
}
