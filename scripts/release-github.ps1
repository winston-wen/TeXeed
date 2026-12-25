param(
    [Parameter(Mandatory)][string]$Version,
    [Parameter(Mandatory)][string]$Commit,
    [Parameter(Mandatory)][string]$Repository,
    [string]$ArtifactDirectory = 'artifacts/release'
)
& (Join-Path $PSScriptRoot '../windows/scripts/release-github.ps1') @PSBoundParameters
