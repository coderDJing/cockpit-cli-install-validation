const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const data = process.env.COCKPIT_TOOLS_DATA_DIR;
const marker = process.env.COCKPIT_SMOKE_LAUNCH_MARKER;
const token = 'synthetic-smoke-token';
const id = 'smoke-codebuddy-cn';
const resultName = 'terminal-dispatch.json';

function prepare(bin) {
  const now = Date.now();
  const account = { id, email: 'cockpit-smoke@example.test', tags: ['sync-target'], created_at: Math.floor(now / 1000), last_used: Math.floor(now / 1000) };
  fs.mkdirSync(path.join(data, 'codebuddy_cn_accounts'), { recursive: true });
  const base = { ...account, id: 'smoke-base', email: 'desktop-base@example.test', tags: ['sync-base'] };
  fs.writeFileSync(path.join(data, 'codebuddy_cn_accounts', base.id + '.json'), JSON.stringify({
    ...base, access_token: 'synthetic-base-token', expires_at: Math.floor(now / 1000) + 86400,
  }));
  fs.writeFileSync(path.join(data, 'provider_current_accounts.json'), JSON.stringify({
    version: '1.0', current_accounts: { codebuddy_cn: base.id },
  }));
  fs.writeFileSync(path.join(data, 'codebuddy_cn_accounts.json'), JSON.stringify({ version: '1.0', accounts: [base, account] }));
  fs.writeFileSync(path.join(data, 'codebuddy_cn_accounts', id + '.json'), JSON.stringify({
    ...account, access_token: token, expires_at: Math.floor(now / 1000) + 86_400, usage_updated_at: now,
    usage_raw: { data: { resources: [{ commodityCode: 'smoke-credits', remaining: 17, expireAt: now + 3 * 3600_000 }] } },
  }));
  fs.mkdirSync(bin, { recursive: true });
  const cli = path.join(bin, 'codebuddy');
  fs.writeFileSync(path.join(data, 'config.json'), JSON.stringify({
    codebuddy_cn_share_sessions_on_switch: false, default_terminal: 'Terminal', codebuddy_cli_path: cli, codebuddy_cn_auto_refresh_minutes: -1,
  }));
  const shebang = '#!' + process.execPath + '\n';
  fs.writeFileSync(cli, shebang + [
    "const assert = require('node:assert/strict');",
    "const fs = require('node:fs');",
    "assert.equal(process.env.CODEBUDDY_AUTH_TOKEN, 'synthetic-smoke-token');",
    "assert.equal(process.env.CODEBUDDY_INTERNET_ENVIRONMENT, 'internal');",
    "assert.ok(process.env.CODEBUDDY_CONFIG_DIR.includes('codebuddy_cli_profiles/accounts/codebuddy_cn_accounts'));",
    "fs.writeFileSync(process.env.COCKPIT_SMOKE_LAUNCH_MARKER, 'synthetic account reached isolated CLI profile\\n');",
  ].join('\n'), { mode: 0o755 });

  // Exercise the app's native launch command with a terminal stand-in on the runner.
  fs.writeFileSync(path.join(bin, 'osascript'), shebang + [
    "const { spawn, spawnSync } = require('node:child_process');",
    "const args = process.argv.slice(2);",
    "const script = args[1] ?? '';",
    "if (!script.includes('--cockpit-codebuddy-cli')) {",
    "  const result = spawnSync('/usr/bin/osascript', args, { stdio: 'inherit' });",
    "  process.exit(result.status ?? 1);",
    "}",
    "const launch = script.match(/do script \"'([^']+)' (--cockpit-codebuddy-cli) ([A-Za-z0-9_-]+)\"/);",
    "if (!launch) process.exit(2);",
    "require('node:fs').writeFileSync(require('node:path').join(process.env.COCKPIT_TOOLS_DATA_DIR, 'terminal-dispatch.json'), JSON.stringify({ executable: launch[1] }));",
    "const child = spawn(launch[1], [launch[2], launch[3]], { detached: true, stdio: 'ignore' });",
    "child.on('error', () => process.exit(1));",
    "child.unref();",
  ].join('\n'), { mode: 0o755 });
}

async function verify(skillFile) {
  const text = fs.readFileSync(skillFile, 'utf8').replace(/\r\n/g, '\n');
  assert.match(text, /^---\nname: cockpit-codebuddy-cn-cli\ndescription: /);
  const commands = text.match(/^cockpit-cli account .+$/gm);
  assert.deepEqual(commands, [
    'cockpit-cli account list codebuddy_cn_cli --json',
    'cockpit-cli account quota codebuddy_cn_cli "ACCOUNT_ID" --json',
    'cockpit-cli account switch codebuddy_cn_cli "ACCOUNT_ID" --json',
  ]);
  const run = (command, selectedId) => {
    const args = command.split(' ').slice(1).map((argument) => argument === '"ACCOUNT_ID"' ? selectedId : argument);
    const result = spawnSync('cockpit-cli', args, { encoding: 'utf8', timeout: 30_000 });
    assert.equal(result.status, 0, result.stderr || String(result.error));
    assert.ok(!result.stdout.includes(token));
    return JSON.parse(result.stdout);
  };
  const accounts = run(commands[0]);
  const selected = accounts.find((entry) => entry.email === 'cockpit-smoke@example.test')?.id;
  assert.equal(selected, id);
  const quota = run(commands[1], selected);
  assert.equal(quota.accountId, selected);
  assert.equal(quota.quota.status, 'available');
  assert.equal(quota.quota.data.remainingCredits, 17);
  assert.ok(Object.hasOwn(quota.rateLimit, 'status'));
  console.log('Copied Skill returned the fixture account ID, 17 credits and a rate-limit status.');
  const launch = run(commands[2], selected);
  assert.equal(launch.accountId, selected);
  assert.equal(launch.effect, 'cli_launch_dispatched');
  for (let i = 0; !fs.existsSync(marker) && i < 120; i += 1) {
    await new Promise((resolve) => setTimeout(resolve, 250));
  }
  assert.ok(fs.existsSync(path.join(data, resultName)), 'the terminal stand-in did not receive a launch command');
  assert.equal(fs.readFileSync(marker, 'utf8').trim(), 'synthetic account reached isolated CLI profile');
  console.log('Copied Skill launched a fresh session with the fixture account and separate CLI profile.');
}

const [operation, argument] = process.argv.slice(2);
if (operation === 'prepare') prepare(argument);
else if (operation === 'verify') verify(argument).catch((error) => { console.error(error); process.exitCode = 1; });
else throw new Error('Expected prepare or verify');
