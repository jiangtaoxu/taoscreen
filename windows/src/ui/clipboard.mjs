import { validText } from '../wire.mjs';

const kind = 'desktop-clipboard.v1';

export class ClipboardBridge {
  constructor({ api, host, allowed, send, failure }) {
    Object.assign(this, { api, host, allowed, send, failure });
    this.revision = 0;
    this.queue = Promise.resolve();
  }

  message(action, values = {}) {
    return this.send({ kind, action, revision: this.revision, enabled: false, local: false, ...values });
  }

  serialize(action) {
    this.queue = this.queue.catch(() => {}).then(() => { if (!this.closed) return action(); });
    return this.queue;
  }

  open() {
    if (this.host && this.allowed()) this.message('status');
    this.timer = setInterval(() => this.serialize(() => this.poll()).catch(() => {}), 250);
  }

  watch(enabled) {
    if (this.host || this.closed) return;
    if (this.enabled === enabled && (this.watching || this.awaiting)) return;
    this.enabled = enabled;
    if (!enabled) {
      this.watching = false;
      this.awaiting = false;
    }
    if (this.supported) {
      this.awaiting = this.message('watch', { enabled }) && enabled;
    }
  }

  async poll() {
    if (!this.watching || !this.allowed()) return;
    const text = await this.api['clipboard-read']();
    if (this.closed || !this.watching || !this.allowed() || !validText(text) || this.lastText === text) return;
    this.lastText = text;
    if (this.host) {
      this.revision++;
      this.message('changed', { text });
    } else this.message('write', { text });
  }

  receive(value) {
    if (value.kind !== kind || !Number.isSafeInteger(value.revision) || value.revision < 0) return Promise.resolve();
    return this.serialize(async () => {
      if (!this.allowed()) return;
      if (!this.host && value.action === 'status') {
        this.supported = true;
        this.watch(this.enabled === true);
        return;
      }
      if (!this.host && value.action === 'failure' && validText(value.text)) {
        this.failure?.(value.text);
        return;
      }
      if (this.host && value.action === 'watch' && typeof value.enabled === 'boolean') {
        this.watching = value.enabled;
        this.lastText = undefined;
        if (this.watching) { await this.poll(); this.message('ready'); }
        return;
      }
      if (!this.host && value.action === 'ready' && this.awaiting) {
        this.revision = Math.max(this.revision, value.revision);
        this.lastText = await this.api['clipboard-read']();
        this.watching = this.enabled && !this.closed;
        this.awaiting = false;
        return;
      }
      if ((!this.watching && !this.awaiting) || !this.allowed()) return;
      if (!this.host && value.action === 'changed' && value.revision > this.revision) {
        this.revision = value.revision;
        if (validText(value.text) && await this.api['clipboard-write'](value.text, false)) this.lastText = value.text;
      } else if (this.host && (value.action === 'write' || value.action === 'paste')) {
        await this.poll();
        if (this.closed || !this.watching || !this.allowed()) return;
        if (value.action === 'paste' && value.request) {
          this.message('failure', { text: 'Windows 支持把文件发送到下载目录。' });
          return;
        }
        if ((value.action === 'write' || value.local === true) && validText(value.text) && value.revision === this.revision) {
          if (!await this.api['clipboard-write'](value.text, true)) return;
          this.lastText = value.text;
          this.revision++;
          this.message('changed', { text: value.text });
        } else if (value.revision !== this.revision) {
          if (validText(this.lastText)) this.message('changed', { text: this.lastText });
          if (value.action === 'write') return;
        }
        if (value.action === 'paste' && !this.closed) {
          this.api.input({ kind: 'key', key: 9, flags: 0x100000, down: true });
          this.api.input({ kind: 'key', key: 9, flags: 0x100000, down: false });
        }
      }
    });
  }

  close() {
    this.watch(false);
    this.closed = true;
    clearInterval(this.timer);
  }
}

export function pasteText(text, send) {
  if (!text || !validText(text)) return false;
  return send({ kind: 'release' }) && send({ kind: 'clipboard', text, transient: true }) &&
    send({ kind: 'key', key: 9, flags: 0x100000, down: true }) && send({ kind: 'key', key: 9, flags: 0x100000, down: false });
}
