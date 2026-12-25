[CmdletBinding(SupportsShouldProcess = $true)]
param([Parameter(Mandatory = $true)][string]$Executable)
& (Join-Path $PSScriptRoot '../windows/scripts/update-shortcuts.ps1') @PSBoundParameters
