#Requires -Version 7.2
param(
    [ValidateSet('Core','Reading','Workspace','Formula','Full','Browser')]
    [string]$Suite
)
& (Join-Path $PSScriptRoot '../windows/scripts/test-windows.ps1') @PSBoundParameters
