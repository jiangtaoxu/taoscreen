import { createHash, randomUUID } from 'node:crypto';
import { mkdir, open, rename, rm, lstat } from 'node:fs/promises';
import { basename, dirname, join } from 'node:path';
import { uuid } from './wire.mjs';

export const chunkSize = 16 * 1024;
export const maxTotalBytes = 2 * 1024 ** 3;
const maxEntries = 1000;

export function fileParts(name) {
  if (typeof name !== 'string' || Buffer.byteLength(name) > 1024) return null;
  const parts = name.split('/');
  if (parts.some(part => !part || part.length > 255 || /[<>:"\\|?*\u0000-\u001f]|[. ]$/.test(part) ||
      /^(?:CON|PRN|AUX|NUL|COM[0-9¹²³]|LPT[0-9¹²³])(?:\.|$)/i.test(part))) return null;
  return parts;
}

export class IncomingFileBatch {
  constructor(root) { this.root = root; this.names = new Map(); }

  async receive(value) {
    if (!uuid.test(value?.id) || !Number.isSafeInteger(value.sequence) || value.drop != null || value.paste === true) throw new Error('文件请求无效。');
    if (value.kind === 'cancel') {
      if (value.id === this.id) await this.close();
      return null;
    }
    if (value.kind === 'begin') {
      if (this.id || value.sequence !== 1 || !Number.isInteger(value.count) || value.count < 1 || value.count > maxEntries ||
          !Number.isSafeInteger(value.bytes) || value.bytes < 0 || value.bytes > maxTotalBytes) throw new Error('文件批次无效。');
      await mkdir(this.root, { recursive: true });
      this.staging = join(this.root, `.partial-${randomUUID()}`);
      await mkdir(this.staging);
      this.id = value.id;
      this.count = value.count;
      this.bytes = value.bytes;
      this.completed = 0;
      this.received = 0;
      this.sequence = 1;
      return null;
    }
    if (value.id !== this.id || !this.staging || value.sequence !== this.sequence + 1) throw new Error('文件批次或顺序无效。');
    this.sequence = value.sequence;
    switch (value.kind) {
      case 'file':
      case 'directory': {
        const parts = fileParts(value.path);
        const directory = value.kind === 'directory';
        if (!parts || this.file || this.completed >= this.count || !Number.isSafeInteger(value.bytes) || value.bytes < 0 ||
            value.bytes > this.bytes - this.received || (directory && value.bytes !== 0)) throw new Error('文件名或大小无效。');
        const key = parts.join('/').normalize('NFC').toLowerCase();
        if (this.names.has(key) || [...this.names].some(([name, isDir]) => (!isDir && key.startsWith(name + '/')) || (!directory && name.startsWith(key + '/')))) {
          throw new Error('文件路径冲突。');
        }
        this.names.set(key, directory);
        const target = join(this.staging, ...parts);
        await mkdir(dirname(target), { recursive: true });
        if (directory) {
          await mkdir(target, { recursive: true });
          this.completed++;
        } else {
          this.file = await open(target, 'wx');
          this.hash = createHash('sha256');
          this.fileBytes = value.bytes;
          this.offset = 0;
        }
        return null;
      }
      case 'chunk': {
        const blob = typeof value.data === 'string' && value.data.length <= Math.ceil(chunkSize / 3) * 4 ? Buffer.from(value.data, 'base64') : null;
        if (!this.file || !blob?.length || blob.length > chunkSize || blob.toString('base64') !== value.data || value.offset !== this.offset ||
            blob.length > this.fileBytes - this.offset) throw new Error('文件片段无效。');
        const { bytesWritten } = await this.file.write(blob);
        if (bytesWritten !== blob.length) throw new Error('文件未完整写入。');
        this.hash.update(blob);
        this.offset += blob.length;
        this.received += blob.length;
        return null;
      }
      case 'endFile':
        if (!this.file || this.offset !== this.fileBytes || this.hash.digest('hex') !== value.digest) throw new Error('文件 SHA-256 校验失败。');
        await this.file.sync();
        await this.file.close();
        this.file = null;
        this.completed++;
        return null;
      case 'finish': {
        if (this.file || this.completed !== this.count || this.received !== this.bytes) throw new Error('文件批次不完整。');
        const folder = join(this.root, `接收-${randomUUID()}`);
        await rename(this.staging, folder);
        this.staging = null;
        return folder;
      }
      default: throw new Error('不支持此文件操作。');
    }
  }

  async close() {
    await this.file?.close().catch(() => {});
    this.file = null;
    if (this.staging) await rm(this.staging, { recursive: true, force: true });
    this.staging = null;
    this.id = null;
    this.names.clear();
  }
}

export class OutgoingFiles {
  constructor() { this.handles = new Map(); }

  async select(paths) {
    if (!paths.length || paths.length > maxEntries || this.handles.size >= 8) throw new Error('当前不能开始新的文件批次。');
    const items = await Promise.all(paths.map(async path => {
      const info = await lstat(path);
      const name = basename(path);
      if (!info.isFile() || !fileParts(name)) throw new Error('请选择普通文件。');
      return { path, name, bytes: info.size };
    }));
    const total = items.reduce((sum, item) => sum + item.bytes, 0);
    if (total > maxTotalBytes || new Set(items.map(item => item.name.toLowerCase())).size !== items.length) throw new Error('文件总大小超限或文件名重复。');
    const id = randomUUID();
    this.handles.set(id, { items, index: 0 });
    return { id, total, items: items.map(({ name, bytes }) => ({ name, bytes })) };
  }

  async next(batchId, index, offset) {
    const batch = this.handles.get(batchId);
    const item = batch?.items[batch.index];
    if (!item || batch.index !== index || (item.offset ?? 0) !== offset) throw new Error('文件读取顺序无效。');
    const file = item.handle ??= await open(item.path, 'r');
    item.hash ??= createHash('sha256');
    if (offset === item.bytes) {
      const info = await file.stat();
      if (info.size !== item.bytes) throw new Error('文件大小在传输期间发生变化。');
      await file.close();
      item.handle = null;
      batch.index++;
      return { digest: item.hash.digest('hex') };
    }
    const output = Buffer.alloc(Math.min(chunkSize, item.bytes - offset));
    const { bytesRead } = await file.read(output, 0, output.length, offset);
    if (bytesRead !== output.length) throw new Error('读取文件未完成。');
    item.hash.update(output);
    item.offset = offset + output.length;
    return { data: output.toString('base64'), length: output.length };
  }

  async close(id) {
    const batch = this.handles.get(id);
    this.handles.delete(id);
    for (const file of batch?.items ?? []) await file.handle?.close().catch(() => {});
  }
}
