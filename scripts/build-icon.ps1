param(
    [string]$Source = 'windows/src/TeXeed.App/Assets/TeXeed.png',
    [string]$Output = 'windows/src/TeXeed.App/Assets/TeXeed.ico'
)
& (Join-Path $PSScriptRoot '../windows/scripts/build-icon.ps1') @PSBoundParameters
