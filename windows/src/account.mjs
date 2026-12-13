import { createHash, randomBytes } from 'node:crypto';
import { maxSignalBytes, parseObject, serverOrigin, uuid } from './wire.mjs';

const secret = /^[\w-]{43}$/;
const signalKinds = new Set(['invite', 'accept', 'reject', 'offer', 'answer', 'candidate', 'end', 'resume', 'keepalive']);
const providers = new Set(['google', 'github']);

export class APIError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

export class Account {
  constructor({ origin, deviceId, deviceName, session, save, emit, allowLocalHTTP = false, transport = fetch }) {
    this.origin = serverOrigin(origin, allowLocalHTTP);
    this.allowLocalHTTP = allowLocalHTTP;
    Object.assign(this, { deviceId, deviceName, session, save, emit, transport });
    this.epoch = 0;
    this.onlineRequested = false;
    this.retry = 1000;
  }

  get summary() { return { origin: this.origin, email: this.session?.email ?? null }; }

  async request(path, { body, access, origin = this.origin } = {}) {
    const headers = { Accept: 'application/json', 'Accept-Language': 'zh-CN' };
    if (access) headers.Authorization = `Bearer ${access}`;
    if (body) headers['Content-Type'] = 'application/json';
    const response = await this.transport(origin + path, {
      method: body ? 'POST' : 'GET', headers, body: body ? JSON.stringify(body) : undefined,
      redirect: 'error', signal: AbortSignal.timeout(15_000)
    });
    const data = parseObject(await response.text(), 256 * 1024);
    if (!response.ok) throw new APIError(response.status, data?.error?.message ?? data?.message ?? `服务请求失败（${response.status}）`);
    return data ?? {};
  }

  async inspect(origin = this.origin) {
    const health = await this.request('/health/ready', { origin });
    if (health.service !== 'taoscreen' || health.status !== 'ready') throw new Error('服务未返回有效的 TaoScreen 标识。');
    return this.request('/v1/auth/providers', { origin });
  }

  async changeOrigin(value) {
    if (this.session) throw new Error('请先退出当前账号。');
    const origin = serverOrigin(value, this.allowLocalHTTP);
    const epoch = ++this.epoch;
    const settings = await this.inspect(origin);
    if (epoch !== this.epoch || this.session) throw new Error('账号状态已变更，请重新打开设置。');
    this.stop();
    this.oauth = null;
    this.origin = origin;
    await this.save(this.origin, null);
    return settings;
  }

  async setTokens(data, epoch, previousEmail) {
    const expires = Date.parse(data.access_expires_at);
    const email = previousEmail ?? data.email;
    if (this.epoch !== epoch) throw new Error('登录状态已变更。');
    if (typeof email !== 'string' || !email.trim() || (previousEmail === undefined && data.device_id !== this.deviceId) ||
        typeof data.access_token !== 'string' || typeof data.refresh_token !== 'string' || !secret.test(data.access_token) ||
        !secret.test(data.refresh_token) || expires <= Date.now() || !Number.isFinite(expires)) {
      throw new Error('服务返回的登录数据不完整。');
    }
    const session = { email, access: data.access_token, refresh: data.refresh_token, expires };
    await this.save(this.origin, session);
    if (this.epoch !== epoch) throw new Error('登录状态已变更。');
    this.session = session;
    this.emit('account', this.summary);
    return session;
  }

  async login(email, password) {
    if (this.session || typeof email !== 'string' || typeof password !== 'string' || email.length > 254 || Buffer.byteLength(password) > 256) {
      throw new Error('登录请求无效。');
    }
    const epoch = ++this.epoch;
    const origin = this.origin;
    await this.inspect(origin);
    if (this.epoch !== epoch) throw new Error('登录状态已变更。');
    const data = await this.request('/v1/auth/login', { origin, body: {
      email: email.trim(), password, device_id: this.deviceId, device_name: this.deviceName
    } });
    await this.setTokens(data, epoch);
    return this.summary;
  }

  async startOAuth(provider) {
    if (!providers.has(provider) || this.session) throw new Error('登录方式无效。');
    const epoch = ++this.epoch;
    const origin = this.origin;
    const settings = await this.inspect(origin);
    if (!settings.providers?.some(p => p.id === provider && p.enabled) || this.epoch !== epoch) throw new Error('服务未启用该登录方式。');
    const path = `/v1/auth/oauth/${provider}`;
    const verifier = randomBytes(32).toString('base64url');
    const state = randomBytes(32).toString('base64url');
    const data = await this.request(path + '/start', { origin, body: {
      state, code_challenge: createHash('sha256').update(verifier).digest('base64url'),
      device_id: this.deviceId, device_name: this.deviceName
    } });
    const url = new URL(data.authorization_url);
    if (this.epoch !== epoch || url.origin !== origin || url.username || url.password || url.hash || url.pathname !== path + '/authorize' ||
        Array.from(url.searchParams).length !== 1 || !secret.test(url.searchParams.get('ticket'))) throw new Error('授权链接无效。');
    this.oauth = { path, verifier, state, expires: Date.now() + 300_000, epoch, origin };
    return url.href;
  }

  async finishOAuth(value) {
    const oauth = this.oauth;
    const url = new URL(value);
    if (!oauth || oauth.epoch !== this.epoch || url.protocol !== 'taoscreen:' || url.host !== 'auth' || url.pathname !== '/callback' ||
        url.username || url.password || url.hash || url.searchParams.getAll('state').length !== 1 || url.searchParams.get('state') !== oauth.state ||
        oauth.expires < Date.now()) throw new Error('登录回调无效或已过期。');
    this.oauth = null;
    const code = url.searchParams.get('code');
    if (Array.from(url.searchParams).length !== 2 || url.searchParams.getAll('code').length !== 1 || !secret.test(code)) {
      throw new Error('第三方登录未完成。');
    }
    const data = await this.request(oauth.path + '/exchange', { origin: oauth.origin, body: {
      state: oauth.state, code, code_verifier: oauth.verifier
    } });
    return this.setTokens(data, oauth.epoch);
  }

  async token() {
    if (!this.session) throw new APIError(401, '请登录 TaoScreen。');
    if (this.session.expires > Date.now() + 30_000) return this.session.access;
    if (!this.refreshing) {
      const epoch = this.epoch;
      const { email, refresh } = this.session;
      this.refreshing = this.request('/v1/auth/refresh', { body: { refresh_token: refresh } })
        .then(data => this.setTokens(data, epoch, email))
        .catch(async error => {
          if (this.epoch === epoch && error.status === 401) await this.clear();
          throw error;
        }).finally(() => { this.refreshing = null; });
    }
    return (await this.refreshing).access;
  }

  async peers() {
    const data = await this.request('/v1/desktop/peers', { access: await this.token() });
    return Array.isArray(data.peers) ? data.peers.filter(peer => uuid.test(peer.id) && typeof peer.name === 'string') : [];
  }

  async configuration() {
    const data = await this.request('/v1/desktop/config', { access: await this.token() });
    return { iceServers: Array.isArray(data.ice_servers) ? data.ice_servers : [], relayAvailable: data.relay_available === true };
  }

  start(host) {
    if (this.onlineRequested && this.host === host) return;
    this.stop();
    this.host = host;
    this.onlineRequested = true;
    this.connect();
  }

  stop() {
    this.onlineRequested = false;
    clearTimeout(this.reconnect);
    const socket = this.socket;
    this.socket = null;
    this.connecting = null;
    socket?.close();
  }

  async connect() {
    if (!this.onlineRequested || this.connecting || this.socket) return;
    const attempt = Symbol();
    this.connecting = attempt;
    try {
      const token = await this.token();
      if (this.connecting !== attempt || !this.onlineRequested) return;
      const url = new URL('/v1/desktop/signal?presence=1', this.origin);
      url.protocol = url.protocol === 'https:' ? 'wss:' : 'ws:';
      if (!this.host) url.searchParams.set('role', 'viewer');
      const socket = new WebSocket(url, { headers: { Authorization: `Bearer ${token}`, 'Accept-Language': 'zh-CN' } });
      this.socket = socket;
      socket.addEventListener('message', event => {
        if (this.socket !== socket) return;
        const value = parseObject(event.data, maxSignalBytes);
        if (!value) return socket.close(1009, 'invalid message');
        if (value.type === 'hello') this.retry = 1000;
        if (value.type === 'session_revoked') {
          this.clear().catch(error => this.emit('error', error.message));
          return;
        }
        this.emit('signal', value);
      });
      socket.addEventListener('close', event => {
        if (this.socket !== socket) return;
        this.socket = null;
        this.emit('offline', null);
        if (event.code === 4001) this.clear().catch(error => this.emit('error', error.message));
        else this.schedule();
      });
    } catch (error) {
      if (this.connecting !== attempt) return;
      this.emit('offline', error.message);
      if (error.status !== 401) this.schedule();
    } finally {
      if (this.connecting === attempt) this.connecting = null;
    }
  }

  schedule() {
    if (!this.onlineRequested) return;
    this.reconnect = setTimeout(() => this.connect(), this.retry);
    this.retry = Math.min(15_000, this.retry * 2);
  }

  send(value) {
    if (this.socket?.readyState !== WebSocket.OPEN) return false;
    if (!signalKinds.has(value?.type) || !uuid.test(value.id) || !uuid.test(value.to)) return false;
    const text = JSON.stringify(value);
    if (Buffer.byteLength(text) > maxSignalBytes || this.socket.bufferedAmount > 256 * 1024) return false;
    this.socket.send(text);
    return true;
  }

  async logout() {
    try {
      if (this.session) await this.request('/v1/auth/logout', { access: await this.token(), body: {} });
    } finally {
      await this.clear();
    }
  }

  async clear() {
    this.epoch++;
    this.session = null;
    this.oauth = null;
    this.stop();
    this.emit('account', this.summary);
    await this.save(this.origin, null);
  }
}
