const { app, safeStorage } = require('electron');
require('node:fs').mkdirSync(process.env.COCKPIT_SMOKE_PROFILE, { recursive: true });
app.setPath('userData', process.env.COCKPIT_SMOKE_PROFILE);
app.whenReady().then(() => { safeStorage.encryptString('installer-smoke'); app.quit(); });
