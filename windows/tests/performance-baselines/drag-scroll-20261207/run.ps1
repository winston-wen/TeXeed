param(
    [Parameter(Mandatory)][string]$Before,
    [Parameter(Mandatory)][string]$After,
    [string]$Output = 'artifacts/drag-scroll-performance'
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$testSource = Join-Path $root 'tests/TeXeed.AppTests'
$outputRoot = [IO.Path]::GetFullPath($Output)
$runs = @(
    @{ Name = 'before-1'; Publish = $Before; Option = '--drag-scroll-baseline' },
    @{ Name = 'after-1'; Publish = $After; Option = '--drag-scroll-only' },
    @{ Name = 'after-2'; Publish = $After; Option = '--drag-scroll-only' },
    @{ Name = 'before-2'; Publish = $Before; Option = '--drag-scroll-baseline' }
)
$hosts = @{}
$report = foreach ($run in $runs) {
    $runPath = Join-Path $outputRoot $run.Name
    $results = Join-Path $runPath 'results'
    $product = (Resolve-Path $run.Publish).Path
    if (!$hosts.ContainsKey($product)) {
        $fixture = Join-Path $runPath 'fixture'
        New-Item -ItemType Directory -Force -Path $fixture | Out-Null
        Copy-Item -Path (Join-Path $testSource '*.cs'),(Join-Path $testSource 'Fixtures') -Destination $fixture -Recurse -Force
        if ($run.Option -eq '--drag-scroll-baseline') {
            # These integration assertions use the new status API. The measurement itself is shared.
            git -C $root show '2235abb:tests/TeXeed.AppTests/AiTurnInputTests.cs' |
                Set-Content -LiteralPath (Join-Path $fixture 'AiTurnInputTests.cs') -Encoding utf8
            if ($LASTEXITCODE -ne 0) { throw 'Could not load the earlier integration assertions' }
        }
        [xml]$project = Get-Content -LiteralPath (Join-Path $testSource 'TeXeed.AppTests.csproj') -Raw
        $references = $project.Project.ItemGroup
        [void]$references.RemoveChild($references.ProjectReference)
        foreach ($file in Get-ChildItem -LiteralPath $product -Filter '*.dll') {
            if ($file.Name -eq 'pdfium.dll') { continue }
            $reference = $project.CreateElement('Reference')
            $reference.SetAttribute('Include', $file.BaseName)
            $hint = $project.CreateElement('HintPath'); $hint.InnerText = $file.FullName
            [void]$reference.AppendChild($hint); [void]$references.AppendChild($reference)
        }
        $projectPath = Join-Path $fixture 'TeXeed.AppTests.csproj'
        $project.Save($projectPath)
        $bin = Join-Path $fixture 'bin/Release/net10.0-windows/win-x64'
        dotnet build $projectPath -c Release -p:NuGetAudit=false | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "Could not build the test host for $product" }
        Copy-Item -LiteralPath (Join-Path $product 'pdfium.dll'),(Join-Path $product 'Themes'),(Join-Path $product 'Assets') -Destination $bin -Recurse -Force
        $hosts[$product] = $bin
    }
    $fixture = $hosts[$product]
    & dotnet (Join-Path $fixture 'TeXeed.AppTests.dll') $run.Option --output $results | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "Drag scroll measurement failed in $($run.Name)" }
    & dotnet (Join-Path $fixture 'TeXeed.AppTests.dll') --ai-turn-input-perf-only --offscreen --output (Join-Path $runPath 'input-results') | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "Waiting input measurement failed in $($run.Name)" }
    $dll = Join-Path $fixture 'TeXeed.dll'
    @{ run = $run.Name; version = (Get-Item $dll).VersionInfo.ProductVersion; sha256 = (Get-FileHash -Algorithm SHA256 $dll).Hash;
       samples = (Get-Content -LiteralPath (Join-Path $results 'drag-scroll.json') -Raw | ConvertFrom-Json);
       waitInput = (Get-Content -LiteralPath (Join-Path $runPath 'input-results/input-perf.json') -Raw | ConvertFrom-Json) }
}
$report | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $outputRoot 'native.json') -Encoding utf8
