import { invoke } from '@tauri-apps/api/core';

function log(stage, detail) {
  void invoke('diagnostics_frontend_stage', { stage: 'cli_smoke_' + stage, detail }).catch(() => {});
}

const deadline = Date.now() + 100_000;
let clicked = false;
let lastReport = 0;

log('driver_started', { platform: navigator.platform, locale: navigator.language });

const timer = setInterval(async () => {
  const dialogs = Array.from(document.querySelectorAll('[role="dialog"]'));
  const text = dialogs.map((dialog) => dialog.textContent?.trim().slice(0, 300));
  let status;
  try {
    status = await invoke('get_desktop_cli_install_status');
  } catch (error) {
    status = String(error);
  }
  if (status === 'installed') {
    log('installed', { clicked, text });
    clearInterval(timer);
    return;
  }
  if (!clicked && status === 'available') {
    const install = dialogs.flatMap((dialog) => Array.from(dialog.querySelectorAll('button')))
      .find((button) => !button.disabled &&
        button.classList.contains('btn-primary') &&
        button.textContent?.includes('cockpit-cli'));
    if (install) {
      log('clicking_install_button', { text: install.textContent });
      clicked = true;
      install.click();
    }
  }
  const now = Date.now();
  if (now - lastReport > 5_000 || now >= deadline) {
    log('dialog_status', { status, clicked, text, hasSeenPrompt: localStorage.getItem('cockpit.desktop-cli.macos-prompt-seen') });
    lastReport = now;
  }
  if (now >= deadline) clearInterval(timer);
}, 500);
