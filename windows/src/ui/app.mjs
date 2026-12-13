import { keyboardPacket, presets, uuid, videoPoint } from '../wire.mjs';
import { readiness, setDeadline } from './session.mjs';
import { DesktopRTC, formatSpeed } from './rtc.mjs';
import { ClipboardBridge, pasteText } from './clipboard.mjs';
import { DesktopFiles } from './files.mjs';

const api = window.tao;
const field = id => document.getElementById(id);
const setText = (id, text) => { field(id).textContent = text ?? ''; };
const hide = (id, value) => { field(id).hidden = value; };
const sessions = new Map();
const video = field('view');
let account, invitation, selected, hosting = localStorage.getItem('hosting') === 'true';
let verifiedNames = false, presence = false, lastRefresh = 0, refreshIndex = 0;
let online = false, resumeSupported = false, keepaliveSupported = false, frame, noticeTimer;
const active = () => sessions.get(selected);
const sharing = () => [...sessions.values()].find(session => session.host);

function notify(message) {
  setText('notice', message);
  hide('notice', !message);
  clearTimeout(noticeTimer);
  noticeTimer = setTimeout(() => hide('notice', true), 4500);
}

const failed = error => notify((error?.message ?? String(error)).replace(/^Error invoking remote method '[^']+': Error: /, ''));
const run = action => Promise.resolve().then(action).catch(failed);
const button = (text, action, style) => {
  const item = document.createElement('button');
  item.textContent = text;
  item.className = style ?? '';
  item.addEventListener('click', () => run(action));
  return item;
};

function viewAccount(summary) {
  const changed = account?.email !== summary.email || account?.origin !== summary.origin;
  account = summary;
  if (!changed) return;
  setText('account-label', summary.email);
  field('server').value = summary.origin;
  field('server').disabled = Boolean(summary.email);
  hide('logout', !summary.email);
  hide('login', Boolean(summary.email));
  hide('desktop', !summary.email);
  if (summary.email) {
    field('hosting').checked = hosting;
    setOnline(false);
    run(() => api.online(hosting));
  } else {
    setOnline(false);
    if (invitation) dismissInvitation();
    for (const session of sessions.values()) close(session, '', false);
    renderDevices([]);
    loadProviders();
  }
}

async function loadProviders() {
  hide('google', true); hide('github', true); hide('password-form', true);
  setText('login-status', '正在查找可用的登录方式…');
  try {
    const result = await api.providers();
    const enabled = new Set((result.providers ?? []).filter(item => item.enabled).map(item => item.id));
    hide('google', !enabled.has('google'));
    hide('github', !enabled.has('github'));
    hide('password-form', result.password_login !== true);
    setText('login-status', enabled.size || result.password_login ? '' : '这个服务器当前没有可用的登录方式。');
  } catch (error) { setText('login-status', '无法连接服务器，请从设置检查服务地址。'); failed(error); }
}

function setOnline(value) {
  online = value;
  field('online-dot').classList.toggle('online', value);
  setText('online-status', value ? hosting ? '在线 · 仅同账号设备可见' : '在线 · 仅作为控制端' : '正在连接信令服务…');
}

function renderDevices(list) {
  const peers = list.filter(device => device.can_host !== false);
  field('device-list').replaceChildren(...peers.map(peer => {
    const row = document.createElement('div');
    row.className = 'device';
    const icon = document.createElement('span');
    icon.className = 'symbol';
    icon.textContent = '▣';
    icon.setAttribute('aria-hidden', 'true');
    const detail = document.createElement('div');
    const name = document.createElement('strong');
    const state = document.createElement('p');
    name.textContent = peer.name;
    state.textContent = '在线 · 可连接';
    detail.append(name, state);
    const connect = button('连接', () => startViewer(peer), 'primary');
    connect.disabled = !online;
    row.append(icon, detail, connect);
    return row;
  }));
  setText('device-count', peers.length);
  hide('empty-devices', peers.length > 0);
}

async function refreshDevices() {
  if (!online || !account?.email) return;
  const ticket = ++refreshIndex;
  const startingAccount = account;
  const peers = await api.peers();
  if (ticket !== refreshIndex || !online) return;
  lastRefresh = Date.now();
  if (online && startingAccount.email === account.email && startingAccount.origin === account.origin) renderDevices(peers);
}

function select(id) {
  const old = active();
  if (old && old.id !== id) {
    stopFrame(old);
    old.rtc?.resetDiagnostics();
    old.diagnostics = '';
    old.rtc?.send({ kind: 'release' });
    old.bridge?.watch(false);
    old.rtc?.audio?.enable(false).catch(() => {});
  }
  video.blur();
  selected = id;
  const session = active();
  if (session?.live) updateReady(session);
  if (session?.soundEnabled) session.rtc?.audio?.enable(true).catch(() => {});
  render();
}

function viewTabs() {
  return [...sessions.values()].filter(session => !session.host).map(session => {
    const tab = button(session.peer.name, () => select(session.id));
    if (session.id === selected) tab.setAttribute('aria-current', 'page');
    return tab;
  });
}

function canControl(session = active()) {
  return session && session.control && !session.locked && readiness(session) === 'ready';
}

function canTransfer(session) {
  return session.files && !session.locked && !session.recovering && !session.mediaDisconnected;
}

function render() {
  const session = active();
  hide('home', Boolean(session));
  hide('remote', !session);
  field('session-tabs').replaceChildren(...viewTabs());
  field('session-dock').replaceChildren(...viewTabs());
  hide('session-dock', Boolean(session) || field('session-dock').childElementCount === 0);
  if (video.srcObject !== (session?.stream ?? null)) video.srcObject = session?.stream ?? null;
  if (session) {
    setText('peer-name', session.peer.name);
    setText('peer-status', session.status);
    setText('waiting', session.status);
    hide('waiting', Boolean(session.frameReady && !session.mediaDisconnected && !session.recovering));
    field('quality').disabled = !session.quality || !!session.qualityRequest || session.recovering;
    field('quality').value = session.qualityRequest?.preset ?? session.quality ?? 'standard';
    field('type-text').disabled = !canControl(session);
    field('clipboard').disabled = !canControl(session) || !session.bridge?.supported;
    field('clipboard').setAttribute('aria-pressed', session.clipboardEnabled === true);
    field('sound').disabled = !session.audio || !session.rtc?.audio;
    field('sound').setAttribute('aria-pressed', session.soundEnabled === true);
    field('send-file').disabled = !canTransfer(session) || session.fileTransfer?.channel.readyState !== 'open';
    setText('connection-stats', session.diagnostics);
  }
  const host = sharing();
  hide('host-bar', !host);
  field('hosting').disabled = Boolean(host || invitation);
  if (host) {
    setText('host-status', [host.peer.name, host.status, host.diagnostics].filter(Boolean).join(' · '));
    hide('return-file', !host.fileReturn || !canTransfer(host) || host.fileTransfer?.channel.readyState !== 'open');
  }
}

function send(session, type, payload) {
  return api.signal({ type, id: session.id, to: session.peer.id, ...(payload ? { payload } : {}) });
}

function stopFrame(session) {
  if (session.frameCallback != null) video.cancelVideoFrameCallback(session.frameCallback);
  session.frameCallback = null;
  session.frameReady = false;
  if (session.live) setDeadline(session, null);
}

function updateReady(session) {
  const phase = readiness(session);
  if (phase === 'pending') return;
  if (phase === 'frame') {
    session.status = '加密连接已建立，等待第一帧画面…';
    if (active() !== session || session.frameCallback != null) return;
    setDeadline(session, 'frame', close);
    if (!session.stream) return;
    if (video.srcObject !== session.stream) video.srcObject = session.stream;
    session.frameCallback = video.requestVideoFrameCallback(() => {
      session.frameCallback = null;
      if (active() !== session || video.srcObject !== session.stream || session.mediaDisconnected) return;
      session.frameReady = true;
      updateReady(session);
      render();
    });
  } else if (phase === 'control') {
    session.status = '正在准备控制通道…';
    setDeadline(session, 'control', close);
  } else {
    setDeadline(session, null);
    session.status = session.locked ? '远程设备已锁定 · 仅观看' : session.control ? '已连接 · 键鼠控制' : '已连接 · 仅观看';
    if (active() === session) session.bridge?.watch(session.clipboardEnabled === true);
  }
}

function restartMedia(session) {
  if (!session.live || session.host || session.recovering || !session.mediaDisconnected) return;
  clearTimeout(session.restartTimer);
  session.restartTimer = setTimeout(() => {
    if (sessions.get(session.id) !== session || session.recovering || !session.mediaDisconnected) return;
    session.queue = session.queue.then(() => session.rtc.restart()).catch(error => close(session, error.message));
  }, 2000);
}

function prepSession(session) {
  sessions.set(session.id, session);
  session.queue = Promise.resolve();
  setDeadline(session, session.host ? 'host' : 'invite', close);
}

async function startViewer(peer) {
  if (peer.can_host === false) throw new Error('此设备仅能发起连接。');
  if (!online || viewTabs().length >= 8) throw new Error('无法开启更多远程会话。');
  const existing = [...sessions.values()].find(session => !session.host && session.peer.id === peer.id);
  if (existing) return select(existing.id);
  const session = { id: crypto.randomUUID(), peer, host: false, status: '等待对方确认…' };
  prepSession(session);
  select(session.id);
  session.qualityKey = JSON.stringify(['videoPreset', account.origin, account.email, peer.id]);
  const preset = localStorage.getItem(session.qualityKey) ?? 'standard';
  if (!Object.hasOwn(presets, preset)) return close(session, '本机记录的画质无效。', false);
  session.config = api.configuration().then(value => ({ value }), error => ({ error }));
  if (!await send(session, 'invite', { videoPreset: preset })) close(session, '信令服务当前离线。', false);
}

function attach(session, iceServers, capture) {
  const current = () => sessions.get(session.id) === session;
  const rtc = new DesktopRTC({
    iceServers, capture,
    transport: (kind, data) => {
      if (!current()) return false;
      if (session.recovering && kind === 'candidate') {
        session.pendingIce ??= [];
        if (session.pendingIce.length < 256) session.pendingIce.push(data);
        return true;
      }
      return session.recovering ? false : send(session, kind, data);
    },
    onTrack: stream => {
      if (!current()) return;
      if (session.stream && session.stream !== stream) stopFrame(session);
      session.stream = stream;
      updateReady(session);
      render();
    },
    onState: state => {
      if (!current()) return;
      if (state === 'failed' || state === 'closed') return close(session, '媒体通道已断开。');
      if (state === 'connected') {
        if (session.live && !session.mediaDisconnected) return;
        setDeadline(session, null);
        clearTimeout(session.mediaTimeout);
        clearTimeout(session.restartTimer);
        session.live = true;
        session.mediaDisconnected = false;
        updateReady(session);
      }
      if (state === 'control-open') {
        session.bridge?.open();
        updateReady(session);
        if (session.host && session.files) session.rtc.send({ kind: 'desktop-session.v1', locked: false, fileDirectories: true, fileReturn: true });
      }
      if (state === 'audio-error') notify('系统声音采集未能启动。');
      if (state === 'disconnected') {
        if (session.mediaDisconnected) return;
        session.mediaDisconnected = true;
        session.diagnostics = '';
        if (!session.host) session.rtc?.send({ kind: 'release' });
        stopFrame(session);
        restartMedia(session);
        if (session.host) api.input({ kind: 'release' });
        else session.bridge?.watch(false);
        session.status = '媒体连接中断，正在等待恢复…';
        clearTimeout(session.mediaTimeout);
        session.mediaTimeout = setTimeout(() => close(session, '媒体连接未恢复。'), 18_000);
      }
      render();
    },
    onPacket: value => processPacket(session, value),
    onFileChannel: channel => {
      session.fileTransfer = new DesktopFiles({ api, channel, sessionId: session.id, host: session.host,
        allow: () => current() && canTransfer(session),
        allowSend: () => !session.host || session.fileReturn, status: notify, ready: render });
    }
  });
  session.rtc = rtc;
  session.bridge = new ClipboardBridge({ api, host: session.host, send: packet => rtc.send(packet),
    allowed: () => current() && canControl(session) && (session.host ? session.allowClipboard : selected === session.id), failure: notify });
  for (const track of capture?.getVideoTracks() ?? []) track.onended = () => close(session, '系统结束了当前屏幕共享。');
}

function processPacket(session, value) {
  if (sessions.get(session.id) !== session) return;
  switch (value.kind) {
    case 'desktop-video.v1':
      if (session.host && !session.recovering && value.action === 'request' && uuid.test(value.requestID)) session.rtc.quality(value.preset, value.requestID).catch(failed);
      else if (!session.host && value.action === 'status' && Object.hasOwn(presets, value.preset)) {
        if (value.requestID && session.qualityRequest?.id.toLowerCase() !== String(value.requestID).toLowerCase()) return;
        if (value.failure) notify(value.failure);
        else {
          session.quality = value.preset;
          if (value.requestID && value.preset === session.qualityRequest.preset) {
            localStorage.setItem(session.qualityKey, value.preset);
          }
        }
        if (value.requestID) { clearTimeout(session.qualityTimer); session.qualityRequest = null; }
        render();
      }
      return;
    case 'desktop-session.v1':
      if (typeof value.locked !== 'boolean') return;
      if (session.host) {
        session.fileReturn = session.files && value.fileReturn === true;
      } else {
        if (value.fileReturn === true && session.files && !session.fileReturn) {
          session.fileReturn = true;
          session.rtc.send({ kind: 'desktop-session.v1', locked: false, fileDirectories: true, fileReturn: true });
        }
        if (value.locked && selected === session.id) release();
        session.locked = value.locked;
        updateReady(session);
      }
      render();
      return;
    case 'desktop-clipboard.v1': session.bridge.receive(value).then(render).catch(failed); return;
    default:
      if (session.host && canControl(session) && ['move', 'button', 'scroll', 'key', 'release', 'clipboard'].includes(value.kind)) api.input(value);
  }
}

function close(session, reason = '', tellPeer = true) {
  if (sessions.get(session.id) !== session) return;
  if (tellPeer && online) send(session, 'end').catch(() => {});
  stopFrame(session);
  clearTimeout(session.restartTimer);
  session.bridge?.close();
  session.fileTransfer?.close();
  sessions.delete(session.id);
  for (const timeout of [session.timeout, session.mediaTimeout, session.recoveryTimeout, session.qualityTimer]) clearTimeout(timeout);
  session.rtc?.close();
  if (session.host) api['stop-share'](session.id).catch(() => {});
  if (selected === session.id) select([...sessions.values()].find(item => !item.host)?.id);
  else render();
  if (reason) notify(reason);
}

async function presentInvite(message) {
  const identity = { id: message.id, peer: { id: message.from }, preset: message.payload?.videoPreset };
  if (!hosting || sharing() || invitation || !online) { await send(identity, 'reject'); return; }
  invitation = identity;
  identity.timer = setTimeout(() => rejectInvite('连接请求已过期。'), 52_000);
  render();
  try {
    const [peers, displays] = await Promise.all([verifiedNames ? [] : api.peers(), api.displays()]);
    if (invitation !== identity || !online) return;
    const peer = verifiedNames
      ? (typeof message.sender_name === 'string' && message.sender_name && { id: message.from, name: message.sender_name })
      : peers.find(device => device.id === identity.peer.id);
    if (identity.preset != null && !Object.hasOwn(presets, identity.preset)) return rejectInvite('不支持请求的画质。');
    if (!peer || !displays.length) return rejectInvite('无法确定同账号设备或共享显示器。');
    identity.peer = peer;
    setText('requester', `${peer.name} 请求查看此 Windows 桌面。`);
    field('display').replaceChildren(...displays.map(display => new Option(display.name, display.id)));
    field('allow-control').checked = true;
    for (const name of ['audio', 'clipboard', 'files']) field(`allow-${name}`).checked = false;
    if (!field('invitation').open) field('invitation').showModal();
  } catch (error) { if (invitation === identity) rejectInvite(error.message); }
}

function dismissInvitation(accepted = false) {
  if (invitation?.accepting && !accepted) api['stop-share'](invitation.id).catch(() => {});
  clearTimeout(invitation?.timer);
  invitation = null;
  field('invitation').close();
  render();
}

function rejectInvite(reason) {
  if (!invitation) return;
  send(invitation, 'reject', reason ? { message: reason } : undefined).catch(() => {});
  dismissInvitation();
}

async function acceptInvite() {
  const item = invitation;
  if (!item || item.accepting) return;
  item.accepting = true;
  const control = field('allow-control').checked;
  const audio = field('allow-audio').checked;
  const allowClipboard = control && field('allow-clipboard').checked;
  const files = control && field('allow-files').checked;
  field('accept').disabled = true;
  let capture;
  try {
    const configTask = api.configuration().then(value => ({ value }), error => ({ error }));
    await api['arm-share'](item.id, field('display').value, { control, audio, clipboard: allowClipboard, files });
    if (invitation !== item) throw new Error('连接请求已结束。');
    capture = await navigator.mediaDevices.getDisplayMedia({ video: { displaySurface: 'monitor' }, audio });
    const { value: config, error } = await configTask;
    if (error) throw error;
    if (invitation !== item || !online) throw new Error('连接请求已结束。');
    const session = { id: item.id, peer: item.peer, host: true, control, audio: capture.getAudioTracks().length > 0,
      files, allowClipboard, status: '正在向对方共享…' };
    dismissInvitation(true);
    prepSession(session);
    try {
      attach(session, config.iceServers, capture);
      if (item.preset) session.rtc.preset = item.preset;
      if (!await send(session, 'accept', { control, audio: session.audio, files })) throw new Error('无法发送共享确认。');
    } catch (error) { close(session, error.message); throw error; }
    render();
  } catch (error) {
    for (const track of capture?.getTracks() ?? []) track.stop();
    await api['stop-share'](item.id);
    if (invitation === item) rejectInvite('Windows 无法开启屏幕共享。');
    throw error;
  } finally { field('accept').disabled = false; }
}

function offline() {
  ++refreshIndex;
  setOnline(false);
  renderDevices([]);
  if (invitation) dismissInvitation();
  for (const session of sessions.values()) {
    if (!session.live) { close(session, '信令连接中断。', false); continue; }
    if (session.host) api.input({ kind: 'release' });
    else {
      session.rtc.send({ kind: 'release' });
      session.bridge?.watch(false);
    }
    if (session.recovering) continue;
    session.recovering = true;
    if (!session.host) stopFrame(session);
    setDeadline(session, null);
    session.status = '信令连接中断，正在恢复…';
    session.recoveryTimeout = setTimeout(() => close(session, '无法恢复原会话，请重新连接。', false), 60_000);
  }
  render();
}

async function signal(data) {
  if (data.type === 'peers_changed' && presence) return refreshDevices();
  if (data.type === 'hello') {
    verifiedNames = data.payload?.sender_name === true;
    presence = data.payload?.presence === true;
    setOnline(true);
    resumeSupported = data.payload?.resume === true;
    keepaliveSupported = data.payload?.keepalive === true;
    run(refreshDevices);
    if (account?.email) run(async () => {
      const value = await api.configuration();
      setText('relay', value.relayAvailable ? '当前服务支持设备直连及 TURN 中继。' : '当前服务支持设备直连，部分跨网连接可能无法建立。');
    });
    for (const session of sessions.values()) {
      if (!session.recovering) continue;
      if (!resumeSupported) { close(session, '服务器不支持恢复原桌面会话。', false); continue; }
      session.resume = crypto.randomUUID();
      await send(session, 'resume', { resume_token: session.resume });
    }
    return;
  }
  if (data.type === 'heartbeat') {
    if (keepaliveSupported) for (const session of sessions.values()) if (session.live && !session.recovering) await send(session, 'keepalive');
    return;
  }
  if (!uuid.test(data.id)) return;
  if (data.type === 'invite' && uuid.test(data.from)) return presentInvite(data);
  if (data.type === 'end' && invitation?.id === data.id && invitation.peer.id === data.from) return dismissInvitation();
  const session = sessions.get(data.id);
  if (!session || (data.type !== 'error' && data.from !== session.peer.id)) return;
  if (data.type === 'end' || data.type === 'reject' || data.type === 'error') {
    return close(session, data.payload?.message || (data.type === 'reject' ? '对方拒绝或当前正忙。' : '远程会话已结束。'), false);
  }
  if (data.type === 'resumed' && session.recovering && session.resume && String(data.payload?.resume_token).toLowerCase() === session.resume) {
    session.recovering = false;
    clearTimeout(session.recoveryTimeout);
    session.resume = null;
    if (session.mediaDisconnected) {
      session.status = '媒体连接中断，正在等待恢复…';
      restartMedia(session);
    } else updateReady(session);
    for (const candidate of session.pendingIce?.splice(0) ?? []) await send(session, 'candidate', candidate);
    render();
    return;
  }
  session.queue = session.queue.then(async () => {
    if (sessions.get(session.id) !== session) return;
    if (data.type === 'accept' && !session.host && !session.rtc) {
      session.control = data.payload?.control === true;
      session.audio = data.payload?.audio === true;
      session.files = data.payload?.files === true;
      setDeadline(session, 'negotiate', close);
      session.status = '正在协商画面与控制通道…';
      render();
      const { value: config, error } = await session.config;
      session.config = null;
      if (error) throw error;
      if (sessions.get(session.id) !== session) return;
      attach(session, config.iceServers);
      await session.rtc.local('offer');
    } else if (session.rtc) await session.rtc.signal(data.type, data.payload);
  }).catch(error => close(session, error.message));
}

function release() {
  cancelAnimationFrame(frame);
  frame = null;
  active()?.rtc?.send({ kind: 'release' });
}

function pointer(event, kind, down) {
  const session = active();
  if (!canControl(session) || (kind === 'move' && document.activeElement !== video)) return;
  const point = videoPoint(video, event.clientX, event.clientY);
  if (!point) return;
  const sendValue = value => { if (active() === session && canControl(session)) session.rtc.send(value); };
  if (kind === 'move') {
    cancelAnimationFrame(frame);
    frame = requestAnimationFrame(() => sendValue({ kind, ...point }));
  } else {
    if (![0, 1, 2].includes(event.button)) return;
    cancelAnimationFrame(frame);
    if (down) { video.focus(); video.setPointerCapture(event.pointerId); }
    sendValue({ kind, ...point, button: [0, 2, 1][event.button], down, clicks: 1 });
  }
}

video.addEventListener('pointermove', event => pointer(event, 'move'));
video.addEventListener('pointerdown', event => pointer(event, 'button', true));
video.addEventListener('pointerup', event => pointer(event, 'button', false));
video.addEventListener('pointercancel', release);
video.addEventListener('blur', release);
video.addEventListener('contextmenu', event => event.preventDefault());
video.addEventListener('wheel', event => {
  const session = active();
  if (!canControl(session) || document.activeElement !== video) return;
  event.preventDefault();
  const multiplier = event.deltaMode === 1 ? 18 : event.deltaMode === 2 ? 300 : 1;
  const scaled = number => Math.max(-1000, Math.min(1000, number * multiplier));
  session.rtc.send({ kind: 'scroll', dx: -scaled(event.deltaX), dy: -scaled(event.deltaY) });
}, { passive: false });

for (const [name, down] of [['keydown', true], ['keyup', false]]) video.addEventListener(name, event => {
  const session = active();
  if (event.ctrlKey && event.altKey && event.code === 'Escape') {
    event.preventDefault(); release(); video.blur(); return;
  }
  if (!canControl(session) || event.isComposing) return;
  const value = keyboardPacket(event, down);
  if (value) { event.preventDefault(); session.rtc.send(value); }
});

field('home-tab').addEventListener('click', () => select(undefined));
field('refresh').addEventListener('click', () => run(refreshDevices));
field('hosting').addEventListener('change', event => run(async () => {
  if (sessions.size) { event.target.checked = hosting; throw new Error('请先结束现有远程会话。'); }
  hosting = event.target.checked;
  localStorage.setItem('hosting', hosting);
  setOnline(false);
  renderDevices([]);
  await api.online(hosting);
}));
field('settings').addEventListener('click', () => field('preferences').showModal());
field('preferences-form').addEventListener('submit', event => {
  event.preventDefault();
  run(async () => {
    const theme = field('theme').value;
    await api.theme(theme);
    localStorage.setItem('theme', theme);
    if (!account.email && field('server').value.trim() !== account.origin) {
      await api.server(field('server').value);
      viewAccount(await api.summary());
    }
    field('preferences').close();
  });
});
field('logout').addEventListener('click', () => run(async () => {
  for (const session of sessions.values()) close(session);
  await api.logout();
  field('preferences').close();
}));
for (const provider of ['google', 'github']) field(provider).addEventListener('click', () => run(async () => {
  await api.oauth(provider);
  setText('login-status', '请在系统浏览器完成登录。');
}));
field('password-form').addEventListener('submit', event => {
  event.preventDefault();
  run(async () => {
    try { viewAccount(await api.login(field('email').value, field('password').value)); }
    finally { field('password').value = ''; }
  });
});
field('invitation-form').addEventListener('submit', event => { event.preventDefault(); run(acceptInvite); });
field('invitation').addEventListener('cancel', event => { event.preventDefault(); rejectInvite(); });
field('reject').addEventListener('click', () => rejectInvite());
field('stop-sharing').addEventListener('click', () => { const session = sharing(); if (session) close(session); });
field('disconnect').addEventListener('click', () => { if (active()) close(active()); });
field('send-file').addEventListener('click', () => run(() => active()?.fileTransfer?.sendFileBatch()));
field('return-file').addEventListener('click', () => run(() => sharing()?.fileTransfer?.sendFileBatch()));
field('full').addEventListener('click', () => run(() => api['toggle-fullscreen']()));
field('type-text').addEventListener('click', () => { if (canControl()) field('compose').showModal(); });
field('compose-form').addEventListener('submit', event => {
  event.preventDefault();
  const session = active();
  if (!canControl(session) || !pasteText(field('compose-text').value, packet => session.rtc.send(packet))) return notify('无法发送输入文字。');
  field('compose-text').value = '';
  field('compose').close();
  video.focus();
});
for (const item of document.querySelectorAll('button[data-close]')) item.addEventListener('click', () => field(item.dataset.close).close());
field('sound').addEventListener('click', () => run(async () => {
  const session = active();
  if (!session?.rtc?.audio) return;
  session.soundEnabled = !session.soundEnabled;
  await session.rtc.audio.enable(session.soundEnabled);
  render();
}));
field('clipboard').addEventListener('click', () => {
  const session = active();
  if (!session?.bridge?.supported) return;
  session.clipboardEnabled = !session.clipboardEnabled;
  session.bridge.watch(session.clipboardEnabled);
  render();
});
field('quality').addEventListener('change', event => {
  const session = active();
  if (!session?.quality || session.qualityRequest) return;
  const request = { id: crypto.randomUUID(), preset: event.target.value };
  if (!session.rtc.send({ kind: 'desktop-video.v1', action: 'request', requestID: request.id, preset: request.preset })) return notify('画质请求未能发送。');
  session.qualityRequest = request;
  session.qualityTimer = setTimeout(() => {
    session.qualityRequest = null;
    render();
    notify('尚未收到被控端的画质确认。');
  }, 8000);
  render();
});

api.subscribe(({ type, value }) => {
  if (type === 'account') viewAccount(value);
  else if (type === 'signal') run(() => signal(value));
  else if (type === 'offline') offline();
  else if (type === 'window-blur') release();
  else if (type === 'share-ended') {
    const session = sessions.get(value.id);
    if (session?.host) close(session, value.reason);
    if (invitation?.id === value.id) rejectInvite(value.reason);
  }
  else if (type === 'error') notify(value);
});
setInterval(() => { if (!presence || Date.now() - lastRefresh >= 60_000) run(refreshDevices); }, 8500);
async function refreshDiagnostics(session) {
  if (!session?.rtc || !session.live || session.mediaDisconnected) return;
  const report = await session.rtc.diagnostics();
  if (report === undefined || session !== (session.host ? sharing() : active()) || session.mediaDisconnected) return;
  const traffic = report?.traffic;
  const speed = traffic ? `↑ ${formatSpeed(traffic.upload)}  ↓ ${formatSpeed(traffic.download)}` : '↑ —  ↓ —';
  if (session.host) {
    session.diagnostics = speed;
    setText('host-status', [session.peer.name, session.status, speed].join(' · '));
  } else {
    session.diagnostics = [report?.relay == null ? '媒体路径确认中' : report.relay ? '服务器中继' : '设备直连',
      report?.rtt == null ? '' : `${report.rtt} ms`, speed,
      video.videoWidth && video.videoHeight ? `${video.videoWidth} × ${video.videoHeight}` : ''].filter(Boolean).join(' · ');
    setText('connection-stats', session.diagnostics);
  }
}
setInterval(() => {
  refreshDiagnostics(active());
  refreshDiagnostics(sharing());
}, 1000);
window.addEventListener('beforeunload', () => {
  for (const session of sessions.values()) close(session);
});
const theme = localStorage.getItem('theme') || 'system';
field('theme').value = theme;
run(() => api.theme(theme));
run(async () => viewAccount(await api.summary()));
