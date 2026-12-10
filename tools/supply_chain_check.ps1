# Fast read-only supply-chain & safety audit for Expense Manager (PFM).
# Verifies:
#   1. pubspec.lock contains only official SDK or https://pub.dev sources (no git/path/third-party hosts).
#   2. Android Gradle files contain no unapproved Maven URLs or plugin repositories.
#   3. No unexpected downloaders or remote-exec calls exist in lib/, tool/, tools/, or .github/.
# Usage:
#   powershell -ExecutionPolicy Bypass -File .\tools\supply_chain_check.ps1
$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$failures = New-Object System.Collections.Generic.List[string]

# 1. Check pubspec.lock sources
$lockPath = Join-Path $repoRoot 'pubspec.lock'
$badSources = Select-String -Path $lockPath -Pattern '^\s*(source|url):' |
  Where-Object { $_.Line -notmatch 'source:\s*(hosted|sdk)\s*$' -and $_.Line -notmatch 'url:\s*"https://pub\.dev"\s*$' }
foreach ($hit in $badSources) {
  $failures.Add("pubspec.lock:$($hit.LineNumber): unexpected package source -> $($hit.Line.Trim())")
}

# 2. Check Gradle files for custom maven URLs
$gradleFiles = @(
  'android\settings.gradle.kts',
  'android\build.gradle.kts',
  'android\app\build.gradle.kts'
) | ForEach-Object { Join-Path $repoRoot $_ } | Where-Object { Test-Path $_ }
$badGradle = Select-String -Path $gradleFiles -Pattern 'maven\s*\(|maven\s*\{|http://'
foreach ($hit in $badGradle) {
  $failures.Add("$($hit.Filename):$($hit.LineNumber): unexpected Gradle repository/HTTP URL -> $($hit.Line.Trim())")
}

# 3. Check scripts and code for downloader / remote-exec primitives
$scanRoots = @('lib', 'tool', 'tools', '.github') |
  ForEach-Object { Join-Path $repoRoot $_ } |
  Where-Object { Test-Path $_ }
$downloadPattern = 'Invoke-WebRequest|Invoke-Expression|\biwr\s|\biex\s|\bcurl(\.exe)?\s|\bwget\s|\bpip\s+install\b|\bnpm\s+install\b|\bwinget\s|\bchoco\s|\bflutter\s+pub\s+add\b|\bdart\s+pub\s+global\b|code\s+--install-extension'
$scanFiles = Get-ChildItem -Path $scanRoots -Recurse -File | Where-Object {
  $_.Name -ne 'supply_chain_check.ps1' -and
  $_.Name -ne 'README.md' -and
  $_.Name -ne 'make_encrypted_fixture.py'
}
$badExec = $scanFiles | Select-String -Pattern $downloadPattern
foreach ($hit in $badExec) {
  $rel = $hit.Path.Substring($repoRoot.Length + 1)
  $failures.Add("${rel}:$($hit.LineNumber): unexpected downloader/installer -> $($hit.Line.Trim())")
}

if ($failures.Count -gt 0) {
  Write-Host 'SUPPLY CHAIN CHECK FAILED:' -ForegroundColor Red
  foreach ($f in $failures) { Write-Host "  - $f" -ForegroundColor Red }
  exit 1
}

Write-Host 'SUPPLY CHAIN CHECK OK (pubspec.lock=pub.dev/sdk only, Gradle=official repos only, zero unexpected downloaders)'
