// Runs with the official Electron executable on an interactive Windows desktop.
// Both WebRTC peers stay in the same process. No account or signaling service is used.
const { app, BrowserWindow, desktopCapturer, protocol, session } = require('electron');
const { writeFileSync } = require('node:fs');
const { join } = require('node:path');

const page = 'taoscreen-smoke://local/';
protocol.registerSchemesAsPrivileged([{ scheme: 'taoscreen-smoke', privileges: { standard: true, secure: true, supportFetchAPI: true } }]);

async function probe() {
  const stream = await navigator.mediaDevices.getDisplayMedia({ video: true, audio: false });
  const host = new RTCPeerConnection();
  const viewer = new RTCPeerConnection();
  const video = document.createElement('video');
  video.muted = true;
  document.body.append(video);
  const chromium = /Chrome\/(\S+)/.exec(navigator.userAgent)?.[1];
  try {
    viewer.addTransceiver('video', { direction: 'recvonly' });
    host.addTrack(stream.getVideoTracks()[0], stream);
    const control = viewer.createDataChannel('control', { ordered: true });
    const roundTrip = new Promise(resolve => {
      host.ondatachannel = ({ channel }) => { channel.onmessage = ({ data }) => channel.send(data); };
      control.onopen = () => { control.send(JSON.stringify({ kind: 'release' })); };
      control.onmessage = ({ data }) => resolve(data);
    });
    const frame = new Promise(resolve => {
      viewer.ontrack = ({ streams }) => {
        video.srcObject = streams[0];
        video.play().then(() => video.requestVideoFrameCallback(resolve));
      };
    });
    async function gather(peer, description) {
      await peer.setLocalDescription(description);
      if (peer.iceGatheringState !== 'complete') await new Promise(resolve => {
        peer.onicegatheringstatechange = () => { if (peer.iceGatheringState === 'complete') resolve(); };
      });
      return peer.localDescription;
    }
    await host.setRemoteDescription(await gather(viewer, await viewer.createOffer()));
    await viewer.setRemoteDescription(await gather(host, await host.createAnswer()));
    await frame;
    const received = JSON.parse(await roundTrip);
    if (!video.videoWidth || !video.videoHeight || received.kind !== 'release') throw new Error('Frame or control packet missing');
    return { chromium, width: video.videoWidth, height: video.videoHeight, control: received.kind };
  } finally {
    stream.getTracks().forEach(track => track.stop());
    host.close();
    viewer.close();
  }
}

const reportPath = join(process.env.TEMP || process.cwd(), 'TaoScreen-Windows-Screen-Smoke.json');
const finish = result => { writeFileSync(reportPath, JSON.stringify(result, null, 2)); app.quit(); };
app.whenReady().then(async () => {
  protocol.handle('taoscreen-smoke', () => new Response('<title>TaoScreen Screen Smoke</title><h1>TaoScreen Windows capture test</h1>', { headers: { 'Content-Type': 'text/html' } }));
  const win = new BrowserWindow({ width: 660, height: 460, webPreferences: { sandbox: true, contextIsolation: true } });
  const allow = (contents, permission) => contents === win.webContents && permission === 'display-capture';
  session.defaultSession.setPermissionCheckHandler(allow);
  session.defaultSession.setPermissionRequestHandler((contents, permission, callback) => callback(allow(contents, permission)));
  session.defaultSession.setDisplayMediaRequestHandler(async (request, callback) => {
    if (!request.userGesture || request.frame?.url !== page) return callback(null);
    const sources = await desktopCapturer.getSources({ types: ['screen'], thumbnailSize: { width: 0, height: 0 } });
    callback(sources.length ? { video: sources[0] } : null);
  });
  await win.loadURL(page);
  const timeout = setTimeout(() => finish({ passed: false, error: 'Timed out waiting for capture or RTC' }), 30_000);
  try { finish({ passed: true, ...await win.webContents.executeJavaScript(`(${probe.toString()})()`, true) }); }
  catch (error) { finish({ passed: false, error: error.message }); }
  finally { clearTimeout(timeout); }
}).catch(error => finish({ passed: false, error: error.message }));
