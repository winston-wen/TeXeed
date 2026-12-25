param(
    [string]$Output = 'artifacts/TeXeed',
    [string]$ArtifactDirectory = 'artifacts/release',
    [string]$ExpectedCommit = ''
)
& (Join-Path $PSScriptRoot '../windows/scripts/package-release.ps1') @PSBoundParameters
