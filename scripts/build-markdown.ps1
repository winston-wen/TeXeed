[CmdletBinding(SupportsShouldProcess)]
param()
& (Join-Path $PSScriptRoot '../windows/scripts/build-markdown.ps1') @PSBoundParameters
