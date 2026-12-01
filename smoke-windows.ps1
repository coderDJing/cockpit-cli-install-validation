$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$inputDir = $env:COCKPIT_WINDOWS_INPUT
$outputDir = $env:COCKPIT_WINDOWS_OUTPUT
$log = Join-Path $outputDir 'windows-install-smoke.log'
$passed = $false
Start-Transcript -Path $log -Force | Out-Null

function Say([string]$message) {
  Write-Output "[$(Get-Date -Format HH:mm:ss)] $message"
}

function Invoke-Setup([string]$file, [string]$arguments) {
  Say "Run $file $arguments"
  $process = Start-Process -FilePath $file -ArgumentList $arguments -WindowStyle Hidden -PassThru -Wait
  if ($process.ExitCode -ne 0) { throw "Exit code $($process.ExitCode) from $file" }
}

function Test-PathEntry([string]$bin, [string]$scope, [bool]$shouldExist) {
  $entries = @([Environment]::GetEnvironmentVariable('Path', $scope) -split ';')
  $hits = @($entries | Where-Object { $_.TrimEnd('\') -ieq $bin.TrimEnd('\') }).Count
  if (($shouldExist -and $hits -ne 1) -or (!$shouldExist -and $hits -ne 0)) {
    throw "PATH ($scope) has $hits occurrences of $bin"
  }
  Say "PATH ($scope) contains $hits occurrences of $bin"
}

function Test-CommandInNewShell([string]$bin, [bool]$shouldExist) {
  $savedPath = $env:Path
  try {
    $env:Path = (@(
      [Environment]::GetEnvironmentVariable('Path','Machine'),
      [Environment]::GetEnvironmentVariable('Path','User')
    ) | Where-Object { $_ }) -join ';'
    $env:COCKPIT_TEST_CLI_BIN = $bin
    $env:COCKPIT_TEST_INSTALLED = if ($shouldExist) { 'yes' } else { 'no' }
    $child = @'
$ErrorActionPreference = 'Stop'
$found = Get-Command cockpit-cli.exe -ErrorAction SilentlyContinue
if ($env:COCKPIT_TEST_INSTALLED -eq 'no') {
  if ($found) { throw "Command still resolves to $($found.Source)" }
  Write-Output 'Fresh PowerShell no longer resolves cockpit-cli'
  exit 0
}
$expected = Join-Path $env:COCKPIT_TEST_CLI_BIN 'cockpit-cli.exe'
if (!$found -or $found.Source -ine $expected) { throw "Expected $expected, found $($found.Source)" }
$version = (& cockpit-cli.exe --version | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or $version -notmatch '^cockpit-cli ') { throw "Unexpected version $version" }
$platforms = (& cockpit-cli.exe account platforms --json | Out-String) | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or 'codebuddy_cn_cli' -notin $platforms -or 'codebuddy_cn' -notin $platforms) {
  throw 'CodeBuddy CLI and desktop targets were not both listed'
}
Write-Output "Fresh PowerShell resolved $($found.Source) and ran $version"
'@
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($child))
    & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -NonInteractive -EncodedCommand $encoded
    if ($LASTEXITCODE -ne 0) { throw "Fresh PowerShell returned $LASTEXITCODE" }
  } finally {
    $env:Path = $savedPath
  }
}

function Wait-Uninstalled([string]$bin, [string]$scope) {
  $exe = Join-Path $bin 'cockpit-cli.exe'
  $deadline = (Get-Date).AddSeconds(40)
  do {
    $path = [Environment]::GetEnvironmentVariable('Path',$scope) -split ';'
    if (!(Test-Path -LiteralPath $exe) -and $bin -notin $path) { break }
    Start-Sleep -Milliseconds 400
  } until ((Get-Date) -ge $deadline)
  if (Test-Path -LiteralPath $exe) { throw "Uninstall left $exe" }
  Test-PathEntry $bin $scope $false
  Test-CommandInNewShell $bin $false
}

function Test-MsiInstall([string]$file, [string]$destination, [string]$expectedDirectory, [string]$label) {
  $registryPath = 'HKCU:\Software\com.jlcodes.cockpit-tools\Shell'
  Invoke-Setup 'msiexec.exe' "/i `"$file`" INSTALLDIR=`"$destination`" /qn /norestart /L*V $outputDir\msi-$label-install.log"
  $bin = Get-ItemPropertyValue -LiteralPath $registryPath -Name 'CliBin'
  $expectedBin = Join-Path $expectedDirectory 'bin'
  if ($bin -ine $expectedBin) { throw "MSI $label installed its CLI to '$bin' instead of '$expectedBin'" }
  Test-PathEntry $bin 'User' $true
  Test-CommandInNewShell $bin $true
  if ($label -eq 'clean') {
    $app = @('cockpit-tools.exe','Cockpit Tools.exe') |
      ForEach-Object { Join-Path $expectedDirectory $_ } |
      Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if (!$app) { throw 'Bundled desktop executable not found' }
    $process = Start-Process -FilePath $app -WindowStyle Hidden -PassThru
    try {
      $deadline = (Get-Date).AddSeconds(120)
      $panelResult = $null
      do {
        $logFiles = Get-ChildItem (Join-Path $env:COCKPIT_TOOLS_DATA_DIR 'logs') -Filter 'app.log*' -ErrorAction SilentlyContinue
        if ($logFiles) {
          $panelResult = Select-String -LiteralPath @($logFiles.FullName) -Pattern 'cli_smoke_panel_(pass|fail)' | Select-Object -Last 1
        }
        if ($panelResult -or $process.HasExited) { break }
        Start-Sleep -Milliseconds 500
      } until ((Get-Date) -ge $deadline)
      if (!$panelResult -or !$panelResult.Line.Contains('cli_smoke_panel_pass')) {
        if ($panelResult) { Say $panelResult.Line }
        foreach ($appLog in $logFiles) { Copy-Item -LiteralPath $appLog.FullName -Destination $outputDir }
        throw 'Windows native platform panel did not pass'
      }
      Say $panelResult.Line
      $cli = Join-Path $bin 'cockpit-cli.exe'
      $skill = Get-Clipboard -Raw
      $commands = @([regex]::Matches($skill, '(?m)^cockpit-cli account .+$') | ForEach-Object { $_.Value.TrimEnd() })
      if ($commands.Count -ne 3) { throw 'Expected three commands in the copied CLI Skill' }
      foreach ($target in @('codebuddy_cn_cli', 'codebuddy_cn')) {
        $accountArgs = @($commands[0].Replace('codebuddy_cn_cli', $target).Split(' ') | Select-Object -Skip 1)
        $accounts = (& $cli @accountArgs | Out-String) | ConvertFrom-Json
        if ($LASTEXITCODE) { throw "$target account list failed" }
        $selected = @($accounts | Where-Object email -eq 'cockpit-smoke@example.test')
        if ($selected.Count -ne 1 -or $selected[0].id -ne 'smoke-codebuddy-cn') { throw "$target failed to resolve the fixture account" }
        $quotaArgs = @($commands[1].Replace('codebuddy_cn_cli', $target).Replace('"ACCOUNT_ID"', $selected[0].id).Split(' ') | Select-Object -Skip 1)
        $quota = (& $cli @quotaArgs | Out-String) | ConvertFrom-Json
        if ($LASTEXITCODE -or $quota.platform -ne 'codebuddy_cn' -or $quota.accountId -ne $selected[0].id) { throw "$target returned a mismatched quota" }
        foreach ($entry in @($selected[0], $quota)) {
          if ($entry.quota.data.remainingCredits -ne 17 -or $entry.quota.data.expiringCredits -ne 17 -or
              $entry.quota.data.hasExpiringCredits -ne $true -or $entry.rateLimit.status -ne 'not_observed') {
            throw "$target returned unexpected credits, expiry or rate-limit state"
          }
        }
        Say "$target list and quota reported 17 remaining and expiring credits and the expected rate-limit status"
      }
      $result = & $cli account switch codebuddy_cn smoke-codebuddy-cn --json
      if ($LASTEXITCODE) { throw "Desktop switch exited $LASTEXITCODE" }
      $reply = $result | ConvertFrom-Json
      if ($reply.effect -ne 'client_credentials_applied' -or $reply.accountId -ne 'smoke-codebuddy-cn') { throw 'Incorrect switch receipt' }
      $deadline = (Get-Date).AddSeconds(45)
      do {
        $sync = Select-String -LiteralPath @($logFiles.FullName) -Pattern 'cli_smoke_sync_pass' | Select-Object -Last 1
        if ($sync) { break }
        Start-Sleep -Milliseconds 300
      } until ((Get-Date) -ge $deadline)
      if (!$sync) { throw 'Desktop credentials applied but the visible current-account badge did not change' }
      Say $sync.Line
    } finally {
      if (!$process.HasExited) { Stop-Process -Id $process.Id; $process.WaitForExit() }
    }
  }
  if ([Environment]::GetEnvironmentVariable('Path','Machine') -cne $initialMachine) { throw 'MSI changed the machine PATH' }
  Invoke-Setup 'msiexec.exe' "/x `"$file`" /qn /norestart /L*V $outputDir\msi-$label-uninstall.log"
  Wait-Uninstalled $bin 'User'
  if (Get-ItemPropertyValue -LiteralPath $registryPath -Name 'CliBin' -ErrorAction SilentlyContinue) {
    throw 'MSI left its CLI registration in the registry'
  }
  if ([Environment]::GetEnvironmentVariable('Path','User') -cne $userWithSentinel -or [Environment]::GetEnvironmentVariable('Path','Machine') -cne $initialMachine) {
    throw 'MSI changed unrelated PATH entries'
  }
  Say "MSI $label installation and removal PASS"
}

try {
  if ($env:GITHUB_ACTIONS -ne 'true' -or !(Test-Path $inputDir) -or !(Test-Path $outputDir)) {
    throw 'This script is restricted to the dedicated GitHub-hosted runner.'
  }
  Say "$env:COMPUTERNAME $env:USERNAME $env:PROCESSOR_ARCHITECTURE Windows $([Environment]::OSVersion.Version)"
  $initialUser = [Environment]::GetEnvironmentVariable('Path','User')
  $initialMachine = [Environment]::GetEnvironmentVariable('Path','Machine')
  $sentinel = 'C:\CockpitSmokeUnrelated'
  $userWithSentinel = ((@($initialUser,$sentinel) | Where-Object { $_ }) -join ';')
  [Environment]::SetEnvironmentVariable('Path',$userWithSentinel,'User')
  $env:COCKPIT_TOOLS_DATA_DIR = Join-Path $env:TEMP 'cockpit-cli-smoke-accounts'
  $env:CODEX_HOME = Join-Path $env:TEMP 'cockpit-cli-smoke-codex'
  $msi = (Get-Item "$inputDir\setup.msi").FullName
  $msiDir = Join-Path ${env:ProgramFiles} 'Cockpit CLI MSI Smoke'
  node ../smoke-skill.cjs prepare (Join-Path $env:RUNNER_TEMP 'codebuddy-fixture-bin')
  if ($LASTEXITCODE) { throw 'Account fixture failed' }
  $profileDir = Join-Path $env:APPDATA 'CodeBuddy CN'
  if (Test-Path $profileDir) { throw 'Expected a clean hosted runner profile' }
  $env:COCKPIT_SMOKE_PROFILE = $profileDir
  $electronDriver = (Resolve-Path ../initialize-clean-profile.cjs).Path
  if (!(Test-Path 'node_modules/electron/dist/electron.exe')) {
    node node_modules/electron/install.js
    if ($LASTEXITCODE) { throw 'The clean-profile fixture could not install Electron' }
  }
  $electron = (Resolve-Path 'node_modules/electron/dist/electron.exe').Path
  $init = Start-Process -FilePath $electron -ArgumentList ('"'+$electronDriver+'"') -WindowStyle Hidden -Wait -PassThru
  if ($init.ExitCode -or !(Test-Path (Join-Path $profileDir 'Local State'))) { throw 'Clean Electron profile failed to initialize' }
  $standIn = Join-Path $env:RUNNER_TEMP 'CodeBuddy CN.exe'
  Copy-Item -LiteralPath (Join-Path $env:WINDIR 'System32/whoami.exe') -Destination $standIn
  $configFile = Join-Path $env:COCKPIT_TOOLS_DATA_DIR 'config.json'
  $cfg = Get-Content -Raw $configFile | ConvertFrom-Json
  $cfg | Add-Member -NotePropertyName codebuddy_cn_app_path -NotePropertyValue $standIn
  $cfg | ConvertTo-Json | Set-Content -Encoding utf8NoBOM -LiteralPath $configFile
  Test-MsiInstall $msi $msiDir $msiDir 'clean'

  $nsis = (Get-Item "$inputDir\setup.exe").FullName
  $nsisDir = Join-Path $env:LOCALAPPDATA 'Cockpit CLI NSIS Smoke'
  $nsisBin = Join-Path $nsisDir 'bin'
  Invoke-Setup $nsis "/S /D=$nsisDir"
  Test-PathEntry $nsisBin 'User' $true
  Test-CommandInNewShell $nsisBin $true
  Invoke-Setup (Join-Path $nsisDir 'uninstall.exe') '/S'
  Wait-Uninstalled $nsisBin 'User'
  if ([Environment]::GetEnvironmentVariable('Path','User') -cne $userWithSentinel) { throw 'NSIS changed unrelated user PATH entries' }
  Say 'NSIS installation and removal PASS'

  Test-MsiInstall $msi $msiDir $nsisDir 'reuse-nsis-location'
  $passed = $true
} catch {
  Say "FAIL: $_"
  Say $_.ScriptStackTrace
  if ($env:COCKPIT_TOOLS_DATA_DIR) {
    Get-ChildItem (Join-Path $env:COCKPIT_TOOLS_DATA_DIR 'logs') -Filter 'app.log*' -ErrorAction SilentlyContinue |
      Copy-Item -Destination $outputDir -Force
  }
} finally {
  Stop-Transcript | Out-Null
  if ($passed) { 'PASS' | Set-Content (Join-Path $outputDir 'result.txt') }
  else { 'FAIL' | Set-Content (Join-Path $outputDir 'result.txt') }
}

if (!$passed) { exit 1 }
