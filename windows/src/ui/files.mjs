import { maxControlBytes, parseObject, uuid } from '../wire.mjs';

const encoder = new TextEncoder();
const decoder = new TextDecoder();

export class DesktopFiles {
  constructor({ api, channel, sessionId, host, allow, allowSend, status, ready }) {
    Object.assign(this, { api, channel, sessionId, host, allow, allowSend, status });
    this.waiting = new Map();
    this.receiveQueue = Promise.resolve();
    this.pending = 0;
    channel.onopen = ready;
    channel.onclose = () => { this.close(); ready(); };
    channel.onmessage = ({ data }) => {
      if (!(data instanceof ArrayBuffer) || data.byteLength > maxControlBytes) return;
      const value = parseObject(decoder.decode(data));
      if (!value || !uuid.test(value.id) || !Number.isInteger(value.sequence)) return;
      if (['ack', 'error'].includes(value.kind)) {
        const result = this.waiting.get(`${value.id}:${value.sequence}`);
        if (result) result(value);
        else if (value.kind === 'error' && this.outgoing === value.id) this.outgoingError = value.message || '远端文件传输失败。';
        return;
      }
      if (this.pending >= 64) return channel.close();
      this.pending++;
      this.receiveQueue = this.receiveQueue.then(() => this.receive(value)).catch(() => {}).finally(() => { this.pending--; });
    };
  }

  send(packet) {
    if (this.closed || this.channel.readyState !== 'open') throw new Error('文件通道已关闭。');
    const bytes = encoder.encode(JSON.stringify(packet));
    if (bytes.length > maxControlBytes || this.channel.bufferedAmount > 512 * 1024) throw new Error('文件通道积压。');
    this.channel.send(bytes);
  }

  async receive(packet) {
    if (this.closed) return;
    const reply = { id: packet.id, sequence: packet.sequence };
    try {
      if (!this.allow()) throw new Error('文件传输未获批准。');
      const result = await this.api['receive-file'](this.sessionId, this.host, packet);
      if (!this.closed) {
        this.send({ ...reply, kind: 'ack', ...(result.complete ? { message: '文件已收到，保存在下载 / TaoScreen。' } : {}) });
        if (result.complete) this.status('文件已校验并保存到下载 / TaoScreen。');
      }
    } catch (error) {
      if (!this.closed) this.send({ ...reply, kind: 'error', message: error.message.slice(0, 400) });
    }
  }

  async sendFileBatch() {
    if (this.closed || this.busy || !this.allow() || !this.allowSend()) return;
    this.busy = true;
    let batch;
    try {
      batch = await this.api['pick-files']();
      if (!batch) return;
      this.outgoing = batch.id;
      this.outgoingError = null;
      let seq = 0;
      const transmit = (kind, details = {}, wait = true) => {
        if (!this.allow() || !this.allowSend() || this.outgoingError) throw new Error(this.outgoingError || '文件传输授权已结束。');
        const packet = { kind, id: batch.id, sequence: ++seq, ...details };
        if (!wait) { this.send(packet); return; }
        return new Promise((resolve, reject) => {
          const key = `${packet.id}:${packet.sequence}`;
          const finish = value => {
            clearTimeout(timer);
            this.waiting.delete(key);
            if (value.kind === 'ack' && !this.outgoingError) resolve(value);
            else reject(new Error(this.outgoingError || value.message || '远端文件传输失败。'));
          };
          const timer = setTimeout(() => finish({ message: '等待对方确认文件时超时。' }), 15_000);
          this.waiting.set(key, finish);
          try { this.send(packet); } catch (error) { finish({ message: error.message }); }
        });
      };
      await transmit('begin', { bytes: batch.total, count: batch.items.length });
      for (const [index, item] of batch.items.entries()) {
        this.status(`正在发送 ${item.name}…`);
        await transmit('file', { path: item.name, bytes: item.bytes });
        let offset = 0;
        while (offset < item.bytes) {
          const chunk = await this.api['read-file'](batch.id, index, offset);
          await transmit('chunk', { offset, data: chunk.data }, (seq + 1) % 8 === 0);
          offset += chunk.length;
        }
        const result = await this.api['read-file'](batch.id, index, offset);
        await transmit('endFile', { digest: result.digest });
      }
      const result = await transmit('finish');
      this.status(result.message || '文件已发送并通过远端校验。');
    } catch (error) {
      if (batch && !this.closed) {
        try { this.send({ kind: 'cancel', id: batch.id, sequence: 0 }); } catch { /* Connection is down. */ }
      }
      if (!this.closed) this.status(error.message);
    } finally {
      this.busy = false;
      this.outgoing = null;
      if (batch) await this.api['close-file'](batch.id);
    }
  }

  close() {
    if (this.closed) return;
    this.closed = true;
    for (const finish of this.waiting.values()) finish({ message: '文件通道已断开。' });
    this.api['close-receiver'](this.sessionId).catch(() => {});
  }
}
