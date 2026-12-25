$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$previousToken = $env:GH_TOKEN
$previousActions = $env:GITHUB_ACTIONS
$previousRef = $env:GITHUB_REF
Push-Location $root
try {
    $env:GITHUB_ACTIONS = 'false'
    $dir = 'artifacts/release-policy-test'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $zip = Join-Path $dir 'TeXeed-9.8.7-win-x64-20261113.zip'
    [IO.File]::WriteAllText((Join-Path (Get-Location) $zip), 'test package')
    $hash = (Get-FileHash $zip -Algorithm SHA256).Hash
    [IO.File]::WriteAllText((Join-Path (Get-Location) "$zip.sha256"), "$hash  $([IO.Path]::GetFileName($zip))`n")
    $env:GH_TOKEN = 'test-token'
    $global:testRelease = $null
    $global:testRef = $null
    $global:testGhCalls = 0
    function global:Invoke-RestMethod {
        param($Uri, $Headers)
        if ($Uri -like '*/releases/tags/*') { return $global:testRelease }
        if ($Uri -like '*/git/ref/tags/*') { return $global:testRef }
        throw "Unexpected API request: $Uri"
    }
    function global:gh {
        $global:testGhCalls++
        $global:testGhArguments = $args
        $global:LASTEXITCODE = 0
        $global:testRelease = @{ html_url = 'https://example.invalid/release'; assets = @(@{ name = 'TeXeed-9.8.7-win-x64-20261113.zip' }, @{ name = 'TeXeed-9.8.7-win-x64-20261113.zip.sha256' }) }
    }
    $params = @{ Version = '9.8.7'; Commit = ('a' * 40); Repository = 'test/project'; ArtifactDirectory = $dir }
    & ./scripts/release-github.ps1 @params
    if ($global:testGhCalls -ne 1) { throw 'A new release must be created exactly once.' }
    if ($global:testGhArguments[2] -cne 'v9.8.7') { throw 'Legacy version tag changed.' }
    & ./scripts/release-github.ps1 @params
    if ($global:testGhCalls -ne 1) { throw 'An existing release must not be overwritten.' }
    $global:testRelease.draft = $true
    $rejected = $false
    try { & ./scripts/release-github.ps1 @params } catch { $rejected = $true }
    if (-not $rejected -or $global:testGhCalls -ne 1) { throw 'A draft release must be rejected.' }
    $global:testRelease.draft = $false
    $global:testRelease.assets = @(@{ name = 'TeXeed-9.8.7-win-x64-20261113.zip' })
    $rejected = $false
    try { & ./scripts/release-github.ps1 @params } catch { $rejected = $true }
    if (-not $rejected -or $global:testGhCalls -ne 1) { throw 'A release missing its matching checksum must be rejected.' }
    $global:testRelease = $null
    $global:testRef = @{ object = @{ type = 'commit'; sha = ('b' * 40) } }
    $rejected = $false
    try { & ./scripts/release-github.ps1 @params } catch { $rejected = $true }
    if (-not $rejected -or $global:testGhCalls -ne 1) { throw 'A tag pointing at another commit must be rejected.' }
    $global:testRef = $null
    [IO.File]::WriteAllText((Join-Path (Get-Location) $zip), 'tampered')
    $rejected = $false
    try { & ./scripts/release-github.ps1 @params } catch { $rejected = $true }
    if (-not $rejected -or $global:testGhCalls -ne 1) { throw 'A modified release package must be rejected.' }
    Write-Host 'PASS: new release, existing release, draft, missing checksum, conflicting tag and checksum mismatch'

    [IO.File]::WriteAllText((Join-Path (Get-Location) $zip), 'test package')
    $env:GITHUB_ACTIONS = 'true'
    $env:GITHUB_REF = 'refs/tags/windows-v9.8.7'
    $rejected = $false
    try { & ./scripts/release-github.ps1 @params } catch { $rejected = $_.Exception.Message -like 'Missing release tag*' }
    if (-not $rejected -or $global:testGhCalls -ne 1) { throw 'CI must not recreate a deleted tag.' }
    $global:testRef = @{ object = @{ type = 'commit'; sha = $params.Commit } }
    & ./scripts/release-github.ps1 @params
    if ($global:testGhCalls -ne 2 -or $global:testGhArguments[2] -cne 'windows-v9.8.7' -or
        $global:testGhArguments -notcontains '--verify-tag') { throw 'Windows release did not use the verified tag.' }
    & ./scripts/release-github.ps1 @params
    $macZip = 'TeXeed-9.8.7-macos-arm64-ci-20261113.zip'
    $global:testRelease.assets = @(@{ name = $macZip }, @{ name = "$macZip.sha256" })
    $rejected = $false
    try { & ./scripts/release-github.ps1 @params } catch { $rejected = $_.Exception.Message -like 'Release *must have a ZIP*' }
    if (-not $rejected) { throw 'A macOS archive cannot satisfy a Windows release.' }
    $global:testRef.object.sha = 'b' * 40
    $rejected = $false
    try { & ./scripts/release-github.ps1 @params } catch { $rejected = $_.Exception.Message -like 'Existing tag*' }
    if (-not $rejected) { throw 'An existing release cannot mask a moved tag.' }
    foreach ($ref in 'refs/pull/1/merge','refs/heads/main','refs/tags/macos-v9.8.7','refs/tags/windows-v9.8.8','refs/tags/feature/win') {
        $env:GITHUB_REF = $ref
        $rejected = $false
        try { & ./scripts/release-github.ps1 @params } catch { $rejected = $_.Exception.Message -like 'Windows *' }
        if (-not $rejected -or $global:testGhCalls -ne 2) { throw "Invalid Windows release trigger accepted: $ref" }
    }
    Write-Host 'PASS: platform version tag, verified ref, idempotent retry, deleted and moved tags, branch and platform separation'
} finally {
    Remove-Item function:global:Invoke-RestMethod, function:global:gh -ErrorAction SilentlyContinue
    $env:GH_TOKEN = $previousToken
    $env:GITHUB_ACTIONS = $previousActions
    $env:GITHUB_REF = $previousRef
    Pop-Location
}
