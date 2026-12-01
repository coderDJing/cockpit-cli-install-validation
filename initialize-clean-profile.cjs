const { app, safeStorage } = require('electron');
app.setPath('userData', process.env.COCKPIT_SMOKE_PROFILE);
app.whenReady().then(() => { safeStorage.encryptString('installer-smoke'); app.quit(); });
