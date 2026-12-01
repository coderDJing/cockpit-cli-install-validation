import { invoke } from '@tauri-apps/api/core';
import { readText } from '@tauri-apps/plugin-clipboard-manager';

const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
async function until(check, label) {
  const end = Date.now() + 75_000;
  do {
    const value = await check();
    if (value) return value;
    await pause(300);
  } while (Date.now() < end);
  throw new Error('Timed out waiting for ' + label);
}

async function verifyPanel() {
  const isMac = /mac/i.test(navigator.platform);
  const log = (stage, detail = {}) => invoke('diagnostics_frontend_stage', { stage: 'cli_smoke_' + stage, detail });
  await log('panel_start', { isMac, locale: navigator.language });
  try {
    const opener = await until(() => document.querySelector('.codebuddy-accounts-page .platform-command-trigger'), 'CodeBuddy CN account panel');
    if (document.querySelector('.platform-command-panel')
      || [...document.querySelectorAll('[role="dialog"] button')].some((button) => button.textContent.includes('cockpit-cli'))) {
      throw new Error('CLI installation appeared before the platform panel was opened');
    }
    opener.click();
    const panel = await until(() => document.querySelector('.platform-command-panel'), 'platform panel');
    const copy = panel.querySelector('.platform-command-copy-skill');
    copy.click();
    await until(async () => {
      const text = await readText();
      return text?.includes('name: cockpit-codebuddy-cn\n') && !text.includes('codebuddy_cn_cli');
    }, 'desktop Skill on the clipboard');
    panel.querySelector('.platform-command-modes button:nth-child(2)').click();
    await until(() => panel.querySelector('code')?.textContent.includes(' codebuddy_cn_cli '), 'CLI-only examples');
    copy.click();
    await until(async () => {
      const text = await readText();
      return text?.includes('name: cockpit-codebuddy-cn-cli\n') && !text.includes(' codebuddy_cn ');
    }, 'CLI Skill on the clipboard');

    if (isMac) {
      const button = await until(() => panel.querySelector('.platform-command-install button'), 'install button');
      button.click();
      await until(() => panel.querySelector('.platform-command-installed'), 'installed confirmation');
    } else if (panel.querySelector('.platform-command-install')) {
      throw new Error('Windows unexpectedly displays manual installation');
    }
    await log('panel_pass', { isMac, desktopSkill: true, cliSkill: true });
  } catch (error) {
    await log('panel_fail', { error: String(error), dialogs: [...document.querySelectorAll('[role="dialog"]')].map(dialog => dialog.textContent.trim().slice(0, 220)) });
  }
}
void verifyPanel();
