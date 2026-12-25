param([string]$Output = "artifacts/TeXeed", [switch]$NoRestore, [switch]$SkipShortcuts, [switch]$SelfContained)
& (Join-Path $PSScriptRoot '../windows/scripts/publish.ps1') @PSBoundParameters
