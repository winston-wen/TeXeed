[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $ReleasePath,

    [string] $OutputPath = (Join-Path $PSScriptRoot 'capture-replay'),

    [switch] $BuildOnly
)

$ErrorActionPreference = 'Stop'
$resolvedRelease = (Resolve-Path -LiteralPath $ReleasePath).Path
$releasedAssembly = Join-Path $resolvedRelease 'TeXeed.dll'
$expectedAssemblyHash = '0E69ECEACAA4BFA3E95C4546A4EBFE92BA34F3C5E77A18E04569B02CD13C63B1'
if ((Get-FileHash -LiteralPath $releasedAssembly -Algorithm SHA256).Hash -ne $expectedAssemblyHash) {
    throw 'The reference requires the original KUMA TeXeed 0.6.20 release assembly.'
}

$absoluteOutput = [IO.Path]::GetFullPath($OutputPath)
if (Test-Path -LiteralPath $absoluteOutput) {
    throw 'Use a new output directory so the fixture starts with a new profile and project.'
}

$fixtureBuild = Join-Path $absoluteOutput 'fixture'
$captures = Join-Path $absoluteOutput 'capture'
$projectFile = Join-Path $PSScriptRoot 'Fixture.csproj'
dotnet build $projectFile -c Release --nologo -o $fixtureBuild "-p:ReleasedDir=$resolvedRelease"
if ($LASTEXITCODE -ne 0) { throw "Fixture build failed with exit code $LASTEXITCODE." }

if (!$BuildOnly) {
    & (Join-Path $fixtureBuild 'TeXeed.AppTests.exe') $captures
    if ($LASTEXITCODE -ne 0) { throw "Fixture run failed with exit code $LASTEXITCODE." }
}
