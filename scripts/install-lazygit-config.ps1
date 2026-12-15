<#
.SYNOPSIS
  Installs docs/lazygit-config.yml as lazygit's config.yml (the O / <C-o> bridge of :Git ui lazygit).

.DESCRIPTION
  The target is lazygit's own config directory (`lazygit --print-config-dir`; without lazygit on PATH the
  OS default). An existing config.yml that differs is backed up next to it as config.yml.bak-<timestamp>
  first. If it holds top-level keys other than `customCommands`, the script stops and lists them: merge
  them into the new file by hand, or pass -Force to replace it anyway (the backup keeps them).

  -Check only compares: exit 0 when the installed file equals the template, 1 when it differs or is
  missing. Nothing is written.

  Run it from a terminal outside the Claude desktop app: the app redirects new files under
  %LOCALAPPDATA% into a folder of its own, so lazygit would never see them. Inside a Claude session
  (CLAUDECODE is set) the script refuses to write and prints the command to run instead.

.EXAMPLE
  pwsh -NoProfile -File scripts/install-lazygit-config.ps1 -Check
.EXAMPLE
  pwsh -NoProfile -File scripts/install-lazygit-config.ps1
#>
[CmdletBinding()]
param(
  [switch]$Check,
  [switch]$Force,
  # The config directory to install into; default: what lazygit reports. For tests.
  [string]$ConfigDir
)

$ErrorActionPreference = 'Stop'
$template = Join-Path (Split-Path -Parent $PSScriptRoot) 'docs/lazygit-config.yml'
if (-not (Test-Path -LiteralPath $template)) { throw "template not found: $template" }

function Get-ConfigDir {
  if (Get-Command lazygit -ErrorAction SilentlyContinue) {
    $dir = (& lazygit --print-config-dir 2>$null | Select-Object -First 1)
    if ($LASTEXITCODE -eq 0 -and $dir) { return $dir.Trim() }
  }
  if ($IsWindows -or $env:OS -eq 'Windows_NT') { return (Join-Path $env:LOCALAPPDATA 'lazygit') }
  if ($env:XDG_CONFIG_HOME) { return (Join-Path $env:XDG_CONFIG_HOME 'lazygit') }
  if ($IsMacOS) { return (Join-Path $HOME 'Library/Application Support/lazygit') }
  return (Join-Path $HOME '.config/lazygit')
}

if (-not $ConfigDir) { $ConfigDir = Get-ConfigDir }
$target = Join-Path $ConfigDir 'config.yml'
$want = [IO.File]::ReadAllText($template)
$have = $null
if (Test-Path -LiteralPath $target) { $have = [IO.File]::ReadAllText($target) }

if ($null -ne $have -and $have -ceq $want) {
  Write-Output "up to date: $target"
  exit 0
}
if ($Check) {
  if ($null -eq $have) { Write-Output "missing: $target" } else { Write-Output "differs from the template: $target" }
  exit 1
}
if ($env:CLAUDECODE) {
  Write-Output 'refused inside a Claude session (the app would redirect the file). Run in a terminal outside the app:'
  Write-Output ("  pwsh -NoProfile -File `"" + $PSCommandPath + "`"")
  exit 2
}

if ($null -ne $have) {
  $extra = @([regex]::Matches($have, '(?m)^([A-Za-z][\w-]*):') | ForEach-Object { $_.Groups[1].Value } |
      Where-Object { $_ -ne 'customCommands' } | Select-Object -Unique)
  if ($extra.Count -gt 0 -and -not $Force) {
    Write-Output ("the installed config has settings of its own: " + ($extra -join ', '))
    Write-Output "merge them into $template by hand, or rerun with -Force (a backup is kept): $target"
    exit 1
  }
  $backup = $target + '.bak-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
  Copy-Item -LiteralPath $target -Destination $backup
  Write-Output "backup: $backup"
} else {
  [void](New-Item -ItemType Directory -Force -Path $ConfigDir)
}
[IO.File]::WriteAllText($target, $want)
Write-Output "installed: $target"
exit 0
