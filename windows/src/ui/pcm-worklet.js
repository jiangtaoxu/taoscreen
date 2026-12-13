class TaoScreenPCM extends AudioWorkletProcessor {
  constructor() {
    super();
    this.packet = new Int16Array(960);
    this.offset = 0;
  }

  process(inputs) {
    const left = inputs[0]?.[0];
    if (!left) return true;
    const right = inputs[0]?.[1] ?? left;
    for (let index = 0; index < left.length; index++) {
      this.packet[this.offset++] = Math.round(Math.max(-1, Math.min(1, left[index])) * 32767);
      this.packet[this.offset++] = Math.round(Math.max(-1, Math.min(1, right[index])) * 32767);
      if (this.offset === this.packet.length) {
        this.port.postMessage(this.packet.buffer, [this.packet.buffer]);
        this.packet = new Int16Array(960);
        this.offset = 0;
      }
    }
    return true;
  }
}

registerProcessor('taoscreen-pcm', TaoScreenPCM);
