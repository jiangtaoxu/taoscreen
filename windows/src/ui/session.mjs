// 每阶段只持有一个截止时间。重复通知不能无限延长等待。
const phases = {
  invite: [60_000, '等待对方响应超时。'],
  host: [45_000, '等待对方建立媒体连接超时。'],
  negotiate: [40_000, '媒体协商超时，请检查网络及中继配置。'],
  frame: [20_000, '已建立连接，但未收到画面，请检查被控端屏幕采集。'],
  control: [20_000, '控制通道未就绪，请重新连接。']
};

export function setDeadline(session, phase, close) {
  if (session.phase === phase) return;
  clearTimeout(session.timeout);
  session.phase = phase;
  if (phase == null) return;
  const [delay, message] = phases[phase];
  session.timeout = setTimeout(() => close(session, message), delay);
}

export function readiness(session) {
  if (!session.live || session.mediaDisconnected || session.recovering) return 'pending';
  if (!session.host && !session.frameReady) return 'frame';
  if (session.control && session.rtc?.control?.readyState !== 'open') return 'control';
  return 'ready';
}
