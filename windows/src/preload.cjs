const { contextBridge, ipcRenderer } = require('electron');

const commands = [
  'summary', 'providers', 'server', 'login', 'oauth', 'logout', 'peers', 'configuration', 'online', 'signal',
  'displays', 'arm-share', 'stop-share', 'clipboard-read', 'clipboard-write', 'toggle-fullscreen', 'theme',
  'pick-files', 'read-file', 'close-file', 'receive-file', 'close-receiver'
];
const api = Object.fromEntries(commands.map(command => [command, (...args) => ipcRenderer.invoke(`tao:${command}`, ...args)]));
api.input = value => ipcRenderer.send('tao:input', value);
api.subscribe = callback => {
  const listener = (_event, value) => callback(value);
  ipcRenderer.on('tao:event', listener);
  return () => ipcRenderer.removeListener('tao:event', listener);
};
contextBridge.exposeInMainWorld('tao', api);
