param(
    [Parameter(Mandatory)][string]$BaselineDll,
    [Parameter(Mandatory)][string]$CandidateDll,
    [string]$Output
)
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$baseline = (Resolve-Path -LiteralPath $BaselineDll).Path
$candidate = (Resolve-Path -LiteralPath $CandidateDll).Path
if (-not $Output) { $Output = Join-Path $repoRoot 'artifacts/ai-workspace-labels-perf' }
$outputRoot = [IO.Path]::GetFullPath($Output)
$hostRoot = Join-Path $outputRoot 'fixture'
New-Item -ItemType Directory -Force -Path $hostRoot | Out-Null
$project = Join-Path $hostRoot 'WorkspaceLabelsPerf.csproj'
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'WorkspaceLabelsPerf.csproj.txt') -Destination $project -Force
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Program.cs.txt') -Destination (Join-Path $hostRoot 'Program.cs') -Force
dotnet build $project -c Release
if ($LASTEXITCODE -ne 0) { throw 'Fixture build failed.' }
$hostBin = Join-Path $hostRoot 'bin/Release/net10.0-windows'
$baselineAssets = Join-Path (Split-Path -Parent $baseline) 'Assets'
Copy-Item -LiteralPath $baselineAssets -Destination $hostBin -Recurse -Force
$hostDll = Join-Path $hostBin 'WorkspaceLabelsPerf.dll'
foreach ($run in @(
    @{ Name = 'before-1'; Assembly = $baseline },
    @{ Name = 'after-1'; Assembly = $candidate },
    @{ Name = 'after-2'; Assembly = $candidate },
    @{ Name = 'before-2'; Assembly = $baseline }
)) {
    $runOutput = Join-Path $outputRoot $run.Name
    dotnet $hostDll $run.Assembly $runOutput | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Fixture run failed ($($run.Name))." }
    $report = Get-Content -LiteralPath (Join-Path $runOutput 'results.json') -Raw | ConvertFrom-Json
    [pscustomobject]@{ Run = $run.Name; Version = $report.version; Median = $report.median }
}
