import { dimensions, maxControlBytes, parseObject, presets, uuid } from '../wire.mjs';
import { RemoteAudio } from './audio.mjs';

const speedNumber = new Intl.NumberFormat('zh-CN', { maximumFractionDigits: 2 });
export function formatSpeed(bytesPerSecond) {
  const [scale, unit] = bytesPerSecond >= 1e9 ? [1e9, 'GB/s'] : bytesPerSecond >= 1e6 ? [1e6, 'MB/s']
    : bytesPerSecond >= 1e3 ? [1e3, 'KB/s'] : [1, 'B/s'];
  return speedNumber.format(bytesPerSecond / scale) + ' ' + unit;
}

export class DesktopRTC {
  constructor({ iceServers, transport, capture, onPacket, onTrack, onState, onFileChannel }) {
    Object.assign(this, { transport, capture, onPacket, onTrack, onState, onFileChannel });
    this.pc = new RTCPeerConnection({ iceServers, bundlePolicy: 'max-bundle' });
    this.incomingCandidates = [];
    this.outgoingCandidates = [];
    this.preset = 'standard';
    this.pending = Promise.resolve();
    this.pc.onicecandidate = ({ candidate }) => {
      if (!candidate || this.closed) return;
      const packet = { candidate: candidate.candidate, mid: candidate.sdpMid, line: candidate.sdpMLineIndex };
      if (this.advertised) Promise.resolve(this.transport('candidate', packet)).catch(() => {});
      else if (this.outgoingCandidates.length < 256) this.outgoingCandidates.push(packet);
    };
    this.pc.onconnectionstatechange = () => {
      this.resetDiagnostics();
      if (!this.closed) this.onState(this.pc.connectionState);
    };
    this.pc.ontrack = ({ track, streams }) => {
      if (track.kind === 'video') this.onTrack(streams[0] ?? new MediaStream([track]));
    };
    this.pc.ondatachannel = ({ channel }) => this.bind(channel);
    if (capture) {
      const track = capture.getVideoTracks()[0];
      this.captureSize = track.getSettings();
      track.contentHint = 'detail';
      this.sender = this.pc.addTrack(track, capture);
    } else {
      this.pc.addTransceiver('video', { direction: 'recvonly' });
      this.bind(this.pc.createDataChannel('control', { ordered: true }));
      this.bind(this.pc.createDataChannel('desktop-files.v1', { ordered: true }));
      this.bind(this.pc.createDataChannel('system-audio', { ordered: false, maxRetransmits: 0 }));
    }
  }

  bind(channel) {
    if (!['control', 'desktop-files.v1', 'system-audio'].includes(channel.label) || this.channels?.has(channel.label)) return channel.close();
    if (!this.channels) this.channels = new Map();
    this.channels.set(channel.label, channel);
    channel.binaryType = 'arraybuffer';
    if (channel.label === 'control') {
      this.control = channel;
      const open = () => {
        this.onState('control-open');
        if (this.capture) {
          this.send({ kind: 'desktop-session.v1', locked: false });
          this.quality(this.preset).catch(() => {});
        }
      };
      channel.onopen = open;
      if (channel.readyState === 'open') open();
      channel.onclose = () => { if (!this.closed) this.onState('failed'); };
      channel.onmessage = ({ data }) => {
        const packet = parseObject(data);
        if (packet) this.onPacket(packet);
      };
    } else if (channel.label === 'desktop-files.v1') this.onFileChannel?.(channel);
    else {
      this.audio = new RemoteAudio(channel);
      if (this.capture?.getAudioTracks().length) {
        const start = () => this.audio.capture(new MediaStream(this.capture.getAudioTracks())).catch(() => this.onState('audio-error'));
        channel.onopen = start;
        if (channel.readyState === 'open') start();
      } else if (!this.capture) channel.onmessage = ({ data }) => this.audio.play(data);
    }
  }

  send(value) {
    if (this.control?.readyState !== 'open') return false;
    const text = JSON.stringify(value);
    if (new TextEncoder().encode(text).length > maxControlBytes) return false;
    if (this.control.bufferedAmount >= 24 * 1024 && ['move', 'scroll'].includes(value.kind)) return false;
    if (this.control.bufferedAmount >= 128 * 1024) { this.onState('failed'); return false; }
    this.control.send(text);
    return true;
  }

  async local(type, restart = false) {
    const pc = this.pc;
    if (this.closed) return;
    this.advertised = false;
    const description = type === 'offer' ? await pc.createOffer({ iceRestart: restart }) : await pc.createAnswer();
    await pc.setLocalDescription(description);
    if (this.closed) return;
    if (!(await this.transport(type, { sdp: description.sdp, iceRestart: restart }))) throw new Error('信令未在线。');
    this.advertised = true;
    for (const candidate of this.outgoingCandidates.splice(0)) await this.transport('candidate', candidate);
  }

  async restart() {
    if (this.closed || this.capture || this.restarting || this.pc.signalingState !== 'stable') return;
    this.restarting = true;
    await this.local('offer', true);
  }

  async signal(type, value) {
    if (this.closed) return;
    if (type === 'candidate') {
      if (!value || typeof value.candidate !== 'string' || !Number.isInteger(value.line)) return;
      const candidate = { candidate: value.candidate, sdpMid: value.mid ?? null, sdpMLineIndex: value.line };
      if (this.pc.remoteDescription && !this.restarting) await this.pc.addIceCandidate(candidate);
      else if (this.incomingCandidates.length < 256) this.incomingCandidates.push(candidate);
      return;
    }
    if (!['offer', 'answer'].includes(type) || typeof value?.sdp !== 'string') return;
    if (this.pc.remoteDescription && !(type === 'offer' && value.iceRestart === true &&
        this.pc.signalingState === 'stable') && !(type === 'answer' && this.restarting)) return;
    if ((type === 'offer') !== Boolean(this.capture)) throw new Error('远程桌面方向与会话不匹配。');
    await this.pc.setRemoteDescription({ type, sdp: value.sdp });
    if (this.closed) return;
    this.restarting = false;
    for (const candidate of this.incomingCandidates.splice(0)) await this.pc.addIceCandidate(candidate);
    if (type === 'offer') await this.local('answer', value.iceRestart === true);
  }

  quality(name, requestID) {
    if (!this.capture || !Object.hasOwn(presets, name) || (requestID && !uuid.test(requestID))) return Promise.resolve();
    const update = async () => {
      if (this.closed) return;
      const track = this.capture.getVideoTracks()[0];
      const { width, height } = dimensions(this.captureSize.width, this.captureSize.height, name);
      const { fps, bitrate } = presets[name];
      try {
        await track.applyConstraints({ width: { max: width }, height: { max: height }, frameRate: { max: fps } });
        const settings = track.getSettings();
        if (!settings.width || !settings.height || settings.width > width || settings.height > height || settings.frameRate > fps + 1) {
          throw new Error('采集设备未应用所选画质。');
        }
        const parameters = this.sender.getParameters();
        for (const encoding of parameters.encodings ?? []) {
          encoding.maxBitrate = bitrate;
          encoding.maxFramerate = fps;
        }
        if (parameters.encodings?.length) await this.sender.setParameters(parameters);
        this.preset = name;
        this.send({ kind: 'desktop-video.v1', action: 'status', preset: name, requestID,
          width: settings.width & ~1, height: settings.height & ~1 });
      } catch (error) {
        this.send({ kind: 'desktop-video.v1', action: 'status', preset: this.preset, requestID, failure: error.message.slice(0, 512) });
      }
    };
    this.pending = this.pending.then(update, update);
    return this.pending;
  }

  resetDiagnostics() {
    this.diagnosticRequest = null;
    this.trafficSample = null;
  }

  async diagnostics() {
    if (this.closed || this.pc.connectionState !== 'connected') return null;
    const request = Symbol();
    this.diagnosticRequest = request;
    const stats = await this.pc.getStats().catch(() => null);
    if (this.closed || request !== this.diagnosticRequest) return;
    // max-bundle 下画面、声音和数据通道使用同一条选中链路。
    const transport = stats && [...stats.values()].find(item => item.type === 'transport' && item.selectedCandidatePairId);
    const pair = transport && stats.get(transport.selectedCandidatePairId);
    const previous = this.trafficSample;
    this.trafficSample = null;
    if (pair?.type !== 'candidate-pair') return null;
    let traffic = null;
    const { id, timestamp, bytesSent, bytesReceived } = pair;
    if (id && Number.isFinite(timestamp) && Number.isSafeInteger(bytesSent) && bytesSent >= 0 &&
        Number.isSafeInteger(bytesReceived) && bytesReceived >= 0) {
      this.trafficSample = { id, timestamp, bytesSent, bytesReceived };
      if (previous?.id === id && timestamp > previous.timestamp &&
          bytesSent >= previous.bytesSent && bytesReceived >= previous.bytesReceived) {
        const seconds = (timestamp - previous.timestamp) / 1000;
        traffic = { upload: (bytesSent - previous.bytesSent) / seconds, download: (bytesReceived - previous.bytesReceived) / seconds };
      }
    }
    const local = stats.get(pair.localCandidateId);
    const remote = stats.get(pair.remoteCandidateId);
    const relay = local?.candidateType === 'relay' || remote?.candidateType === 'relay';
    return { traffic, relay: relay || (local?.candidateType && remote?.candidateType ? false : null),
      rtt: Number.isFinite(pair.currentRoundTripTime) ? Math.round(pair.currentRoundTripTime * 1000) : null };
  }

  close() {
    this.closed = true;
    this.resetDiagnostics();
    this.audio?.close();
    for (const channel of this.channels?.values() ?? []) channel.close();
    this.pc.close();
    for (const track of this.capture?.getTracks() ?? []) track.stop();
  }
}
