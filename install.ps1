# Install the agy-auto-approve skill into the DSH user skill directory.
#   .\install.ps1              copy  -> %USERPROFILE%\.dsh\skills\agy-auto-approve
#   .\install.ps1 -Link        junction -> same path (git pull updates it live)
#   .\install.ps1 -Uninstall   remove the installed skill
[CmdletBinding()]
param(
    [string]$Destination = (Join-Path $env:USERPROFILE '.dsh\skills\agy-auto-approve'),
    [switch]$Link,
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
$source = Join-Path $PSScriptRoot 'skills\agy-auto-approve'

function Remove-Existing([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return }
    $item = Get-Item -LiteralPath $path -Force
    if ($item.LinkType) { $item.Delete() } else { Remove-Item -LiteralPath $path -Recurse -Force }
}

if ($Uninstall) {
    if (Test-Path -LiteralPath $Destination) {
        Remove-Existing $Destination
        Write-Host "removed: $Destination"
    } else {
        Write-Host "not installed: $Destination"
    }
    return
}

if (-not (Test-Path -LiteralPath $source)) { throw "skill source not found: $source" }

$parent = Split-Path -Parent $Destination
if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }

Remove-Existing $Destination

if ($Link) {
    New-Item -ItemType Junction -Path $Destination -Target $source | Out-Null
    Write-Host "linked: $Destination -> $source"
} else {
    Copy-Item -LiteralPath $source -Destination $Destination -Recurse -Force
    Write-Host "copied: $source -> $Destination"
}

Write-Host ''
Write-Host 'Done. Open a new DSH session; the skill catalog should list agy-auto-approve.'
