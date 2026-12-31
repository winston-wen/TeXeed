#Requires -Version 7.2
param([switch]$Light, [switch]$NoBuild, [switch]$Recovery, [switch]$ExternalEdit)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
foreach ($command in 'dotnet','pdftotext','xelatex','latexmk') { Get-Command $command -ErrorAction Stop | Out-Null }
if (!$NoBuild) {
    dotnet restore TeXeed.slnx -r win-x64 --locked-mode -m:1
    dotnet build windows/tests/TeXeed.AppTests -c Release --no-restore -m:1
}
$out = 'artifacts/luna-' + [guid]::NewGuid().ToString('N')
Write-Host $out
$theme = if ($Light) { '--light' } else { '' }
if ($ExternalEdit -and $Recovery) { throw 'Run each scenario separately.' }
if ($ExternalEdit) { $theme += ' --external-edit' }
if ($Recovery) { $theme += ' --recovery' }
& "$PSScriptRoot/private-desktop.ps1" -Run ([scriptblock]::Create("./windows/tests/TeXeed.AppTests/bin/Release/net10.0-windows/win-x64/TeXeed.AppTests.exe --luna-daily --output $out $theme"))
