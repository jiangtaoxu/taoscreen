import { spawn } from 'node:child_process';
import { win32 } from 'node:path';
import { windowsInput } from './wire.mjs';

const script = "$ErrorActionPreference='Stop'; Add-Type -Path $env:TAOSCREEN_INPUT_SOURCE -ReferencedAssemblies System.dll,System.Core.dll,System.Web.Extensions.dll,System.Windows.Forms.dll; [TaoScreen.NativeInput]::Run()";

export class NativeInput {
  constructor(source, failure) {
    this.source = source;
    this.failure = failure;
    this.active = false;
  }

  start(bounds) {
    this.pendingText = null;
    this.textKeyUp = false;
    if (!this.child) {
      const powershell = win32.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
      const child = spawn(powershell, ['-NoLogo', '-NoProfile', '-NonInteractive', '-Sta', '-Command', script], {
        env: { ...process.env, TAOSCREEN_INPUT_SOURCE: this.source }, windowsHide: true, stdio: ['pipe', 'ignore', 'pipe']
      });
      this.child = child;
      const stopped = () => {
        if (this.child !== child) return;
        this.child = null;
        if (this.active) this.failure('Windows 键鼠服务已停止，共享已结束。');
      };
      child.once('error', stopped);
      child.once('exit', stopped);
      child.stdin.on('error', stopped);
      child.stderr.resume();
    }
    this.active = true;
    this.write({ kind: 'bounds', ...bounds });
  }

  receive(value, allowClipboard) {
    if (!this.active) return;
    const event = windowsInput(value);
    const pasteKey = event?.vk === 86 && event.modifiers === 1;
    if (this.textKeyUp) {
      this.textKeyUp = false;
      if (pasteKey && !event.down) return;
    }
    if (value?.kind === 'clipboard') {
      this.pendingText = value.transient === true && event?.text ? { text: event.text, expires: Date.now() + 2000 } : null;
      if (this.pendingText || !allowClipboard) return;
    } else if (this.pendingText) {
      const pending = this.pendingText;
      this.pendingText = null;
      if (pending.expires >= Date.now() && pasteKey && event.down) {
        this.textKeyUp = true;
        this.write({ kind: 'text', text: pending.text });
        return;
      }
    }
    if (event) this.write(event);
  }

  write(event) {
    const stream = this.child?.stdin;
    if (!stream || stream.destroyed) return;
    if (stream.writableLength > 256 * 1024) {
      if (event.kind === 'move') return;
      if (event.kind !== 'release') {
        this.failure('Windows 键鼠服务积压，共享已结束。');
        return;
      }
    }
    stream.write(JSON.stringify(event) + '\n');
  }

  stop() {
    this.active = false;
    this.pendingText = null;
    this.textKeyUp = false;
    this.write({ kind: 'release' });
  }

  close() {
    this.stop();
    this.child?.stdin.end();
  }
}
