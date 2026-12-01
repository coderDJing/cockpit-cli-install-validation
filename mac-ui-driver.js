import { invoke } from '@tauri-apps/api/core';
import { listen } from '@tauri-apps/api/event';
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

function hasExpectedSkill(text, target, effect) {
  if (!text?.includes('name: cockpit-' + target.replaceAll('_', '-') + '\n')) return false;
  const commands = text.match(/^cockpit-cli account .+$/gm) ?? [];
  if (commands.length !== 3 || commands.some(command => command.split(' ')[3] !== target)) return false;
  const examples = [...text.matchAll(/^```json\n([\s\S]*?)\n```$/gm)].map(match => JSON.parse(match[1]));
  if (examples.length !== 3) return false;
  const [accounts, quota, reply] = examples;
  return accounts[0]?.id === quota.accountId && reply.accountId === quota.accountId
    && quota.platform === 'codebuddy_cn' && reply.platform === target && reply.effect === effect;
}

async function verifyPanel() {
  const isMac = /mac/i.test(navigator.platform);
  const log = (stage, detail = {}) => invoke('diagnostics_frontend_stage', { stage: 'cli_smoke_' + stage, detail });
  await log('panel_start', { isMac, locale: navigator.language });
  try {
    const opener = await until(() => document.querySelector('.codebuddy-accounts-page .page-tabs .filter-tab:has(svg.lucide-terminal)'), 'CodeBuddy CN account panel');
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
      return hasExpectedSkill(text, 'codebuddy_cn', 'client_credentials_applied');
    }, 'desktop Skill on the clipboard');
    panel.querySelector('.platform-command-modes button:nth-child(2)').click();
    await until(() => panel.querySelector('code')?.textContent.includes(' codebuddy_cn_cli '), 'CLI-only examples');
    copy.click();
    await until(async () => {
      const text = await readText();
      return hasExpectedSkill(text, 'codebuddy_cn_cli', 'cli_launch_dispatched');
    }, 'CLI Skill on the clipboard');

    if (isMac) {
      const button = await until(() => panel.querySelector('.platform-command-install button'), 'install button');
      button.click();
      await until(() => panel.querySelector('.platform-command-installed'), 'installed confirmation');
    } else if (panel.querySelector('.platform-command-install')) {
      throw new Error('Windows unexpectedly displays manual installation');
    }
    const page = document.querySelector('.codebuddy-accounts-page');
    const currentTag = tag => [...page.querySelectorAll('.ghcp-account-card.current .tag-pill')].some(el => el.textContent.trim() === tag);
    page.querySelector('.page-tabs .filter-tab').click();
    await until(() => currentTag('sync-base'), 'original current account badge');
    let switchEvent;
    await listen('accounts:current-changed', ({payload}) => {
      if (payload.platformId !== 'codebuddy_cn' || payload.reason !== 'automation-switch') return;
      switchEvent = payload;
      void log('sync_event', { id: payload.accountId });
    });
    await log('panel_pass', { isMac, desktopSkill: true, cliSkill: true, initialCurrent: 'smoke-base' });
    if (!isMac) {
      await until(() => switchEvent?.accountId === 'smoke-codebuddy-cn' && currentTag('sync-target'), 'desktop switch updates the open account card');
      if (currentTag('sync-base')) throw new Error('Two current accounts after desktop switch');
      await log('sync_pass', { refreshedWithoutReload: true });
    }
  } catch (error) {
    await log('panel_fail', { error: String(error), dialogs: [...document.querySelectorAll('[role="dialog"]')].map(dialog => dialog.textContent.trim().slice(0, 220)) });
  }
}
void verifyPanel();
