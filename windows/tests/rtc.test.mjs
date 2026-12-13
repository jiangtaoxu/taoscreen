import test from 'node:test';
import assert from 'node:assert/strict';
import { readiness, setDeadline } from '../src/ui/session.mjs';
import { DesktopRTC, formatSpeed } from '../src/ui/rtc.mjs';

class TestChannel {
  constructor(label) { this.label = label; this.readyState = 'connecting'; }
  close() { this.readyState = 'closed'; }
}

class TestPeer {
  constructor() { this.operations = []; }
  createDataChannel(label) { return new TestChannel(label); }
  addTransceiver(type, { direction }) { this.operations.push([type, direction]); }
  addTrack(track) { this.operations.push(['track', track.kind]); return {}; }
  async createOffer() { return { type: 'offer', sdp: 'viewer-sdp' }; }
  async createAnswer() { return { type: 'answer', sdp: 'host-sdp' }; }
  async setLocalDescription(description) {
    this.operations.push(['local', description.type]);
    this.onicecandidate({ candidate: { candidate: 'candidate:local', sdpMid: '0', sdpMLineIndex: 0 } });
  }
  async setRemoteDescription(description) {
    this.remoteDescription = description;
    this.operations.push(['remote', description.type]);
  }
  async addIceCandidate(candidate) { this.operations.push(['ice', candidate.candidate]); }
  close() { this.operations.push(['close']); }
}

test('Windows viewer offers only after creating all three Mac-compatible channels', async () => {
  globalThis.RTCPeerConnection = TestPeer;
  const sent = [];
  const rtc = new DesktopRTC({ iceServers: [], transport: (kind, payload) => { sent.push([kind, payload]); return true; }, onState() {} });
  assert.deepEqual([...rtc.channels.keys()], ['control', 'desktop-files.v1', 'system-audio']);
  await rtc.signal('candidate', { candidate: 'candidate:mac', mid: '0', line: 0 });
  await rtc.local('offer');
  assert.deepEqual(sent.map(([kind]) => kind), ['offer', 'candidate']);
  await rtc.signal('answer', { sdp: 'mac-answer' });
  assert.deepEqual(rtc.pc.operations, [['video', 'recvonly'], ['local', 'offer'], ['remote', 'answer'], ['ice', 'candidate:mac']]);
  rtc.close();
});

test('Windows host attaches the display before answering a Mac offer', async () => {
  globalThis.RTCPeerConnection = TestPeer;
  let stopped = false;
  const track = { kind: 'video', getSettings: () => ({ width: 970, height: 593 }), stop: () => { stopped = true; } };
  const capture = { getVideoTracks: () => [track], getTracks: () => [track] };
  const sent = [];
  const rtc = new DesktopRTC({ iceServers: [], capture, transport: kind => { sent.push(kind); return true; }, onState() {} });
  await rtc.signal('candidate', { candidate: 'candidate:mac', mid: '0', line: 0 });
  await rtc.signal('offer', { sdp: 'mac-offer' });
  assert.deepEqual(rtc.pc.operations, [['track', 'video'], ['remote', 'offer'], ['ice', 'candidate:mac'], ['local', 'answer']]);
  assert.deepEqual(sent, ['answer', 'candidate']);
  rtc.close();
  assert(stopped);
});

test('原会话仅允许控制端发起一次在途 ICE 重启，接受第二次应答', async () => {
  globalThis.RTCPeerConnection = TestPeer;
  const sent = [];
  const rtc = new DesktopRTC({ iceServers: [], transport: (kind, data) => { sent.push([kind, data]); return true; }, onState() {} });
  await rtc.local('offer');
  await rtc.signal('answer', { sdp: 'first' });
  rtc.pc.signalingState = 'stable';
  rtc.pc.createOffer = async options => {
    assert.equal(options.iceRestart, true);
    return { type: 'offer', sdp: 'next' };
  };
  await rtc.restart();
  await rtc.restart();
  assert.deepEqual(sent.map(([type]) => type), ['offer', 'candidate', 'offer', 'candidate']);
  assert.equal(sent[2][1].iceRestart, true);
  await rtc.signal('candidate', { candidate: 'candidate:new', line: 0 });
  await rtc.signal('answer', { sdp: 'second' });
  assert.equal(rtc.pc.remoteDescription.sdp, 'second');
  assert.deepEqual(rtc.pc.operations.slice(-2), [['remote', 'answer'], ['ice', 'candidate:new']]);
  await rtc.signal('answer', { sdp: 'duplicate' });
  assert.equal(rtc.pc.remoteDescription.sdp, 'second');
  rtc.close();
});

test('授权接近超时时仍留出独立协商时间，重复事件不续期', t => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const session = {};
  const failures = [];
  const close = (_, message) => failures.push(message);
  setDeadline(session, 'invite', close);
  t.mock.timers.tick(59_000);
  setDeadline(session, 'negotiate', close);
  t.mock.timers.tick(39_999);
  assert.deepEqual(failures, []);
  setDeadline(session, 'negotiate', close);
  t.mock.timers.tick(1);
  assert.match(failures[0], /协商/);
  setDeadline(session, 'frame', close);
  setDeadline(session, null);
  t.mock.timers.tick(30_000);
  assert.equal(failures.length, 1);
});

test('视频轨道和控制通道提前到达时不能跳过首帧，网络恢复也必须独立验证', () => {
  const session = { stream: {}, control: true, rtc: { control: { readyState: 'open' } } };
  assert.equal(readiness(session), 'pending');
  session.live = true;
  assert.equal(readiness(session), 'frame');
  session.frameReady = true;
  assert.equal(readiness(session), 'ready');
  session.rtc.control.readyState = 'connecting';
  assert.equal(readiness(session), 'control');
  session.control = false;
  assert.equal(readiness(session), 'ready');
  session.recovering = true;
  assert.equal(readiness(session), 'pending');
  session.recovering = false;
  session.mediaDisconnected = true;
  assert.equal(readiness(session), 'pending');
});

test('按选中链路的实际采样间隔计算本机收发速率，切换和断线时清空', async () => {
  globalThis.RTCPeerConnection = TestPeer;
  const rtc = new DesktopRTC({ iceServers: [], onState() {} });
  rtc.pc.connectionState = 'connected';
  const pair = { id: 'one', type: 'candidate-pair', timestamp: 1000, bytesSent: 10, bytesReceived: 20, currentRoundTripTime: 0.02 };
  const other = { ...pair, id: 'two', timestamp: 4000, bytesSent: 10000, bytesReceived: 20000 };
  const transport = { type: 'transport', selectedCandidatePairId: 'one' };
  const stats = new Map([['transport', transport], ['one', pair], ['two', other]]);
  rtc.pc.getStats = async () => stats;
  assert.equal((await rtc.diagnostics()).traffic, null);
  Object.assign(pair, { timestamp: 2500, bytesSent: 1510, bytesReceived: 3020 });
  const report = await rtc.diagnostics();
  assert.equal(report.rtt, 20);
  assert.deepEqual(report.traffic, { upload: 1000, download: 2000 });
  pair.timestamp += 1000;
  assert.deepEqual((await rtc.diagnostics()).traffic, { upload: 0, download: 0 });
  transport.selectedCandidatePairId = 'two';
  assert.equal((await rtc.diagnostics()).traffic, null);
  Object.assign(other, { timestamp: 5000, bytesSent: 0 });
  assert.equal((await rtc.diagnostics()).traffic, null);
  other.timestamp += 1000;
  delete other.bytesReceived;
  assert.equal((await rtc.diagnostics()).traffic, null);
  Object.assign(other, { timestamp: 7000, bytesReceived: 21000 });
  assert.equal((await rtc.diagnostics()).traffic, null);
  const pending = rtc.diagnostics();
  rtc.pc.connectionState = 'disconnected';
  rtc.pc.onconnectionstatechange();
  assert.equal(await pending, undefined);
  rtc.pc.connectionState = 'connected';
  rtc.pc.onconnectionstatechange();
  other.timestamp += 1000;
  assert.equal((await rtc.diagnostics()).traffic, null);
  stats.delete('transport');
  assert.equal(await rtc.diagnostics(), null);
  rtc.close();
  assert.equal(formatSpeed(0), '0 B/s');
  assert.equal(formatSpeed(1500), '1.5 KB/s');
  assert.equal(formatSpeed(1250000), '1.25 MB/s');
});
