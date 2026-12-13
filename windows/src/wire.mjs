export const officialServer = 'https://taoscreen.xujiangtao.com';
export const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export const maxSignalBytes = 64 * 1024;
export const maxControlBytes = 32 * 1024;
const utf8 = new TextEncoder();

export const presets = Object.freeze({
  economy: { edge: 1280, fps: 15, bitrate: 4_000_000 },
  standard: { edge: 1920, fps: 30, bitrate: 8_000_000 },
  smooth: { edge: 1920, fps: 60, bitrate: 16_000_000 },
  high: { edge: 2560, fps: 30, bitrate: 16_000_000 },
  ultra: { edge: 3840, fps: 30, bitrate: 24_000_000 }
});

export function serverOrigin(value, allowLocalHTTP = false) {
  const url = new URL(value.trim());
  const local = allowLocalHTTP && url.protocol === 'http:' && url.hostname === '127.0.0.1';
  if ((!local && url.protocol !== 'https:') || url.username || url.password || url.pathname !== '/' || url.search || url.hash) {
    throw new Error('请输入不含路径和凭据的 TaoScreen HTTPS 地址。');
  }
  return url.origin;
}

export function parseObject(text, limit = maxControlBytes) {
  if (typeof text !== 'string' || utf8.encode(text).length > limit) return null;
  try {
    const value = JSON.parse(text);
    return value && typeof value === 'object' && !Array.isArray(value) ? value : null;
  } catch {
    return null;
  }
}

export function validText(value) {
  return typeof value === 'string' && utf8.encode(value).length <= 16 * 1024;
}

export function dimensions(width, height, name) {
  const { edge } = presets[name];
  const pixels = edge * edge * 9 / 16;
  const scale = Math.min(1, edge / width, edge / height, Math.sqrt(pixels / (width * height)));
  return { width: Math.max(2, Math.floor(width * scale / 2) * 2), height: Math.max(2, Math.floor(height * scale / 2) * 2) };
}

// DOM physical code, macOS virtual key and Windows virtual key. Windows numpad
// and right-side modifier identity survive a Windows-to-Windows connection.
const keyboard = {
  KeyA:[0,65], KeyS:[1,83], KeyD:[2,68], KeyF:[3,70], KeyH:[4,72], KeyG:[5,71],
  KeyZ:[6,90], KeyX:[7,88], KeyC:[8,67], KeyV:[9,86], KeyB:[11,66], KeyQ:[12,81],
  KeyW:[13,87], KeyE:[14,69], KeyR:[15,82], KeyY:[16,89], KeyT:[17,84], KeyO:[31,79],
  KeyU:[32,85], KeyI:[34,73], KeyP:[35,80], KeyL:[37,76], KeyJ:[38,74], KeyK:[40,75],
  KeyN:[45,78], KeyM:[46,77], Digit1:[18,49], Digit2:[19,50], Digit3:[20,51],
  Digit4:[21,52], Digit6:[22,54], Digit5:[23,53], Equal:[24,187], Digit9:[25,57],
  Digit7:[26,55], Minus:[27,189], Digit8:[28,56], Digit0:[29,48], BracketRight:[30,221],
  BracketLeft:[33,219], Enter:[36,13], Quote:[39,222], Semicolon:[41,186], Backslash:[42,220],
  Comma:[43,188], Slash:[44,191], Period:[47,190], Tab:[48,9], Space:[49,32], Backquote:[50,192],
  Backspace:[51,8], Escape:[53,27], MetaRight:[54,92], MetaLeft:[55,91], ShiftLeft:[56,160],
  CapsLock:[57,20], AltLeft:[58,164], ControlLeft:[59,162], ShiftRight:[60,161],
  AltRight:[61,165], ControlRight:[62,163], NumpadDecimal:[65,110], NumpadMultiply:[67,106],
  NumpadAdd:[69,107], NumLock:[71,144], NumpadDivide:[75,111], NumpadEnter:[76,13],
  NumpadSubtract:[78,109], Numpad0:[82,96], Numpad1:[83,97], Numpad2:[84,98],
  Numpad3:[85,99], Numpad4:[86,100], Numpad5:[87,101], Numpad6:[88,102],
  Numpad7:[89,103], Numpad8:[91,104], Numpad9:[92,105], F5:[96,116], F6:[97,117],
  F7:[98,118], F3:[99,114], F8:[100,119], F9:[101,120], F11:[103,122], F10:[109,121],
  F12:[111,123], Insert:[114,45], Home:[115,36], PageUp:[116,33], Delete:[117,46],
  F4:[118,115], End:[119,35], F2:[120,113], PageDown:[121,34], F1:[122,112],
  ArrowLeft:[123,37], ArrowRight:[124,39], ArrowDown:[125,40], ArrowUp:[126,38]
};
const macKeys = new Map(Object.entries(keyboard).map(([code, keys]) => [keys[0], code]));
const remoteModifiers = { shift: 0x20000, control: 0x40000, alt: 0x80000, command: 0x100000 };
const commandShortcuts = /^(Key[ACSVXZQFWT]|Tab|Backspace|Arrow(Left|Right))$/;
const extended = /^(Arrow|Numpad(Enter|Divide)|AltRight|ControlRight|Meta|Insert|Home|End|Page|Delete|NumLock)/;

export function keyboardPacket(event, down) {
  const keys = keyboard[event.code];
  if (!keys) return null;
  let flags = event.shiftKey ? remoteModifiers.shift : 0;
  if (event.altKey) flags |= remoteModifiers.alt;
  if (event.metaKey || (event.ctrlKey && commandShortcuts.test(event.code))) flags |= remoteModifiers.command;
  else if (event.ctrlKey) flags |= remoteModifiers.control;
  const windowsFlags = (event.ctrlKey ? 1 : 0) | (event.shiftKey ? 2 : 0) | (event.altKey ? 4 : 0) | (event.metaKey ? 8 : 0);
  return { kind: 'key', key: keys[0], flags, down, windowsCode: event.code, windowsFlags };
}

export function windowsInput(value) {
  const { kind, down } = value ?? {};
  if (kind === 'release') return { kind };
  if (kind === 'clipboard' && validText(value.text)) return { kind, text: value.text };
  if (kind === 'scroll' && [value.dx, value.dy].every(x => Number.isFinite(x) && Math.abs(x) <= 1000)) {
    return { kind, dx: value.dx, dy: value.dy };
  }
  if ((kind === 'move' || kind === 'button') && [value.x, value.y].every(x => Number.isFinite(x) && x >= 0 && x <= 1)) {
    if (kind === 'move') return { kind, x: value.x, y: value.y };
    if ([0, 1, 2].includes(value.button) && typeof down === 'boolean') return { kind, x: value.x, y: value.y, button: value.button, down };
  }
  if (kind !== 'key' || typeof down !== 'boolean' || !Number.isInteger(value.key)) return null;
  const nativeCode = Object.hasOwn(keyboard, value.windowsCode) && keyboard[value.windowsCode][0] === value.key;
  const code = nativeCode ? value.windowsCode : macKeys.get(value.key);
  if (!code) return null;
  if (!nativeCode && code.startsWith('Meta')) return { kind, vk: code === 'MetaLeft' ? 162 : 163, down, extended: code === 'MetaRight', modifiers: 0 };
  const flags = Number.isSafeInteger(value.flags) ? value.flags : 0;
  const compatibilityModifiers = ((flags & (remoteModifiers.control | remoteModifiers.command)) ? 1 : 0) |
    ((flags & remoteModifiers.shift) ? 2 : 0) | ((flags & remoteModifiers.alt) ? 4 : 0);
  const modifiers = nativeCode && Number.isInteger(value.windowsFlags) ? value.windowsFlags & 15 : compatibilityModifiers;
  return { kind, vk: keyboard[code][1], down, extended: extended.test(code), modifiers };
}

export function videoPoint(video, clientX, clientY) {
  const bounds = video.getBoundingClientRect();
  const scale = Math.min(bounds.width / video.videoWidth, bounds.height / video.videoHeight);
  const width = video.videoWidth * scale;
  const height = video.videoHeight * scale;
  if (!width || !height) return null;
  const x = (clientX - bounds.left - (bounds.width - width) / 2) / width;
  const y = (clientY - bounds.top - (bounds.height - height) / 2) / height;
  return { x: Math.max(0, Math.min(1, x)), y: Math.max(0, Math.min(1, y)) };
}
