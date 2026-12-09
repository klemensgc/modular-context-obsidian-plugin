import { allowsDockMicrophone } from "@mc/daemon";

/** Obsidian exposes Electron's remote API on desktop. The board itself is an
 * isolated browser renderer with no Node access, even though the plugin has it. */
export class DockWindow {
  private window: any = null;

  async open(port: number): Promise<boolean> {
    if (this.window && !this.window.isDestroyed()) {
      this.window.show();
      this.window.focus();
      return true;
    }
    try {
      const electron = require("electron");
      const remote = electron.remote;
      if (!remote?.BrowserWindow || !remote?.screen) return false;
      const area = remote.screen.getPrimaryDisplay().workArea;
      const width = Math.min(440, area.width), height = Math.min(680, area.height);
      const url = `http://127.0.0.1:${port}/`;
      const win = new remote.BrowserWindow({
        title: "Tablica agentów", width, height,
        x: area.x + area.width - width - 16, y: area.y + area.height - height - 16,
        minWidth: 360, minHeight: 480, alwaysOnTop: true, show: false,
        backgroundColor: "#1b1a18", autoHideMenuBar: true,
        webPreferences: { nodeIntegration: false, contextIsolation: true, sandbox: true, webSecurity: true, partition: "mc-agent-board" },
      });
      this.window = win;
      win.on("closed", () => { if (this.window === win) this.window = null; });
      win.webContents.setWindowOpenHandler(() => ({ action: "deny" }));
      win.webContents.on("will-navigate", (event: { preventDefault(): void }, destination: string) => {
        if (destination !== url) event.preventDefault();
      });
      const session = win.webContents.session;
      session.setPermissionRequestHandler((contents: any, permission: string, callback: (ok: boolean) => void, details: any) =>
        callback(!win.isDestroyed() && allowsDockMicrophone("request", url, win.webContents, contents, permission, details)));
      session.setPermissionCheckHandler((contents: any, permission: string, requestingOrigin: string, details: any) =>
        !win.isDestroyed() && allowsDockMicrophone("check", url, win.webContents, contents, permission, details, requestingOrigin));
      await win.loadURL(url);
      if (!win.isDestroyed()) win.show();
      return true;
    } catch {
      this.close();
      return false;
    }
  }

  close() {
    if (this.window && !this.window.isDestroyed()) this.window.close();
    this.window = null;
  }
}
