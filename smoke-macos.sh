#!/usr/bin/env bash
set -euo pipefail
original="$PWD/target/release/bundle/macos/Cockpit Tools.app"
dmg="$RUNNER_TEMP/cockpit-cli-smoke.dmg"
mountpoint="$(mktemp -d)"
app='/Applications/Cockpit CLI Smoke.app'
link='/usr/local/bin/cockpit-cli'
job_pid=
cleanup() {
  local status=$?
  if [ "$status" -ne 0 ]; then tail -n 100 "$RUNNER_TEMP/mac-app.log" 2>/dev/null || true; fi
  if [ -n "$job_pid" ]; then kill "$job_pid" 2>/dev/null || true; fi
  hdiutil detach -quiet "$mountpoint" 2>/dev/null || true
}
trap cleanup EXIT
expected_arch="${EXPECTED_MAC_ARCH:-arm64}"
test "$(uname -m)" = "$expected_arch"
test ! -e "$app"
test ! -e "$link" && test ! -L "$link"
test ! -e /opt/homebrew/bin/cockpit-cli && test ! -L /opt/homebrew/bin/cockpit-cli

codesign --force --deep --sign - "$original"
for attempt in 1 2 3; do
  if node scripts/release/package-local-dmg.cjs --app "$original" --output "$dmg"; then break; fi
  if [ "$attempt" -eq 3 ]; then exit 1; fi
  echo "DMG creation attempt $attempt failed. Retrying after the disk image service settles."
  sleep 8
done
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$mountpoint" "$dmg"
test "$(readlink "$mountpoint/Applications")" = /Applications
sudo ditto "$mountpoint/Cockpit Tools.app" "$app"
hdiutil detach -quiet "$mountpoint"
codesign --verify --deep --strict "$app"
binary="$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$app/Contents/Info.plist")"
executable="$app/Contents/MacOS/$binary"
file "$executable"
lipo "$executable" -verify_arch "$expected_arch"

# Grant the runner user ownership of the command directory in this disposable VM.
sudo mkdir -p /usr/local/bin
sudo chown "$(id -u):$(id -g)" /usr/local/bin
test -w /usr/local/bin
sed -n '/^on run argv$/,/^end run$/p' src-tauri/src/commands/desktop_cli_install.rs > "$RUNNER_TEMP/mac-auth.applescript"
osacompile -o "$RUNNER_TEMP/mac-auth.scpt" "$RUNNER_TEMP/mac-auth.applescript"
echo 'The administrator authorization script compiles.'

fixture="$(mktemp -d)"
ln -s "$executable" "$fixture/cockpit-cli"
"$fixture/cockpit-cli" --version | grep -E '^cockpit-cli '
"$fixture/cockpit-cli" account platforms --json | jq -e 'index("codebuddy_cn_cli") != null'
echo 'The binary installed from the DMG handles shell invocation through a symlink.'

export LANG=en_US.UTF-8
# A new macOS login can have an untyped pasteboard. Give it a distinct plain
# text value so polling can distinguish the pending asynchronous copy.
printf '%s' 'awaiting Cockpit Skill' | /usr/bin/pbcopy
test "$(/usr/bin/pbpaste)" = 'awaiting Cockpit Skill'
export COCKPIT_TOOLS_DATA_DIR="$RUNNER_TEMP/cockpit-smoke-data"
export CODEX_HOME="$RUNNER_TEMP/cockpit-smoke-codex"
export COCKPIT_SMOKE_LAUNCH_MARKER="$RUNNER_TEMP/codebuddy-smoke-launched"
node ../smoke-skill.cjs prepare "$RUNNER_TEMP/codebuddy-fixture-bin"
export PATH="$RUNNER_TEMP/codebuddy-fixture-bin:$PATH"
"$executable" > "$RUNNER_TEMP/mac-app.log" 2>&1 &
job_pid=$!
for attempt in $(seq 1 120); do
  if grep -Fq cli_smoke_panel_pass "$RUNNER_TEMP/mac-app.log"; then break; fi
  if grep -Fq cli_smoke_panel_fail "$RUNNER_TEMP/mac-app.log"; then break; fi
  if ! kill -0 "$job_pid" 2>/dev/null; then echo 'App exited before the platform panel test completed'; exit 1; fi
  sleep 1
done
if ! grep -Fq cli_smoke_panel_pass "$RUNNER_TEMP/mac-app.log"; then
  grep -F 'cli_smoke_' "$RUNNER_TEMP/mac-app.log" || true
  echo 'The platform panel test did not succeed.'
  exit 1
fi
test "$(readlink "$link")" = "$executable"
grep -F cli_smoke_panel_pass "$RUNNER_TEMP/mac-app.log"
echo 'The platform panel copied both Skills and installed the expected symlink.'
/bin/zsh -lc 'command -v cockpit-cli; cockpit-cli --version; cockpit-cli account platforms --json' > "$RUNNER_TEMP/mac-cli.log"
sed -n '1,2p' "$RUNNER_TEMP/mac-cli.log"
test "$(sed -n '1p' "$RUNNER_TEMP/mac-cli.log")" = "$link"
tail -n +3 "$RUNNER_TEMP/mac-cli.log" | jq -e 'index("codebuddy_cn") != null and index("codebuddy_cn_cli") != null'
if "$link" --invalid-option > "$RUNNER_TEMP/mac-stdout.log" 2> "$RUNNER_TEMP/mac-stderr.log"; then exit 1; fi
test ! -s "$RUNNER_TEMP/mac-stdout.log"
grep -i 'unexpected' "$RUNNER_TEMP/mac-stderr.log"
/usr/bin/pbpaste > "$RUNNER_TEMP/copied-platform-skill.md"
node ../smoke-skill.cjs verify "$RUNNER_TEMP/copied-platform-skill.md"
test "$(sqlite3 "$COCKPIT_TOOLS_DATA_DIR/provider_current_accounts.sqlite" "SELECT account_id FROM current_refs WHERE platform='codebuddy_cn';")" = smoke-base
if grep -Fq cli_smoke_sync_event "$RUNNER_TEMP/mac-app.log"; then echo 'CLI-only launch changed desktop selection'; exit 1; fi
echo 'CLI-only launch preserved the original desktop account.'
echo "macOS $expected_arch DMG, platform panel and copied Skill PASS."
