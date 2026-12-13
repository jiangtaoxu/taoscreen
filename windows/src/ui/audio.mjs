export class RemoteAudio {
  constructor(channel) { this.channel = channel; }

  async capture(stream) {
    const context = new AudioContext({ sampleRate: 48_000 });
    this.context = context;
    await context.audioWorklet.addModule('./pcm-worklet.js');
    if (this.closed) return;
    const output = new AudioWorkletNode(context, 'taoscreen-pcm');
    this.captureNode = output;
    output.port.onmessage = ({ data }) => {
      if (this.channel.readyState === 'open' && this.channel.bufferedAmount <= 24 * 1024) this.channel.send(data);
    };
    context.createMediaStreamSource(stream).connect(output).connect(context.destination);
    await context.resume();
  }

  async enable(enabled) {
    this.enabled = enabled;
    if (!enabled) {
      this.next = 0;
      if (this.context?.state === 'running') await this.context.suspend();
      return;
    }
    if (!this.context) this.context = new AudioContext({ sampleRate: 48_000 });
    await this.context.resume();
  }

  play(data) {
    const context = this.context;
    if (!this.enabled || context?.state !== 'running' || !(data instanceof ArrayBuffer) || !data.byteLength || data.byteLength > 16384 || data.byteLength % 4) return;
    const now = context.currentTime;
    if (this.next > now + 0.18) return;
    const samples = new Int16Array(data);
    const buffer = context.createBuffer(2, samples.length / 2, 48_000);
    for (let channel = 0; channel < 2; channel++) {
      const output = buffer.getChannelData(channel);
      for (let i = 0; i < output.length; i++) output[i] = samples[2 * i + channel] / 32768;
    }
    const source = context.createBufferSource();
    source.buffer = buffer;
    source.connect(context.destination);
    const start = Math.max(now + 0.025, this.next || 0);
    source.start(start);
    this.next = start + buffer.duration;
  }

  close() {
    this.closed = true;
    this.captureNode?.disconnect();
    this.context?.close().catch(() => {});
  }
}
