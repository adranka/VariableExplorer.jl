// Runs before the page in the Electron window, and gives it the zoom level, which only Electron's main
// process knows. Its other half is ELECTRON_ZOOM in src/VariableExplorer.jl. In a browser there is none
// of this. It replaces the preload script of Electron.jl, which only has `sendMessageToJulia`.
const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('electronZoom', {
  onChange: (f) => { ipcRenderer.on('variable-explorer-zoom', (event, percent) => f(percent)); },
  reset: () => ipcRenderer.send('variable-explorer-zoom-reset'),
});
