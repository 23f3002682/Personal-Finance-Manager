# Portable verification for Windows PowerShell: get deps, regenerate code, check formatting, analyze, test.
# Usage: .\tools\check.ps1 [-NoCodegen] [-NoTest] [-Offline]
# Requires `flutter` on PATH (Flutter 3.47.5 / Dart 3.13.4, see docs/TECH_STACK.md).
param(
  [switch]$NoCodegen,
  [switch]$NoTest,
  [switch]$Offline
)
$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $PSScriptRoot '..')

# Acquire a cross-worktree Flutter/Gradle lock on Windows (AGENTS.md §3) so parallel runs never collide.
$lockFile = Join-Path $env:TEMP 'pfm-flutter.lock'
$lockAcquired = $false
$deadline = (Get-Date).AddMinutes(25)
while (-not $lockAcquired) {
  try {
    $fs = [System.IO.File]::Open($lockFile, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
    $bytes = [System.Text.Encoding]::UTF8.GetBytes("pid=$PID`ntime=$((Get-Date).ToString('o'))`n")
    $fs.Write($bytes, 0, $bytes.Length)
    $fs.Close()
    $lockAcquired = $true
  } catch [System.IO.IOException] {
    if (Test-Path $lockFile) {
      $raw = Get-Content -Path $lockFile -Raw -ErrorAction SilentlyContinue
      if ($raw -match 'pid=(\d+)') {
        $ownerPid = [int]$Matches[1]
        if (-not (Get-Process -Id $ownerPid -ErrorAction SilentlyContinue)) {
          Remove-Item $lockFile -Force -ErrorAction SilentlyContinue
          continue
        }
      }
    }
    if ((Get-Date) -gt $deadline) {
      throw "Timed out waiting for Flutter lock $lockFile"
    }
    Start-Sleep -Seconds 3
  }
}

try {
  if ($Offline) {
    flutter pub get --offline
  } else {
    flutter pub get
  }
  if ($LASTEXITCODE -ne 0) { throw "flutter pub get failed (exit $LASTEXITCODE)" }
  if (-not $NoCodegen) {
    dart run build_runner build --delete-conflicting-outputs
    if ($LASTEXITCODE -ne 0) { throw "build_runner failed (exit $LASTEXITCODE)" }
  }
  dart format --output=none --set-exit-if-changed lib test tool integration_test
  if ($LASTEXITCODE -ne 0) { throw "dart format failed (exit $LASTEXITCODE)" }
  flutter analyze
  if ($LASTEXITCODE -ne 0) { throw "flutter analyze failed (exit $LASTEXITCODE)" }
  if (-not $NoTest) {
    flutter test
    if ($LASTEXITCODE -ne 0) { throw "flutter test failed (exit $LASTEXITCODE)" }
  }
  Write-Host 'CHECK OK'
} finally {
  if ($lockAcquired) {
    Remove-Item $lockFile -Force -ErrorAction SilentlyContinue
  }
}
