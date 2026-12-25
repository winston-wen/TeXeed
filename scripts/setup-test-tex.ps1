param([switch]$Formula)
& (Join-Path $PSScriptRoot '../windows/scripts/setup-test-tex.ps1') @PSBoundParameters
