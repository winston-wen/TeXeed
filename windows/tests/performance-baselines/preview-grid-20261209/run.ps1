param([Parameter(Mandatory)][string[]]$ReleaseDirectory, [Parameter(Mandatory)][string]$Output, [string]$AdditionalSample)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../../../..')).Path
$outputRoot = (New-Item -ItemType Directory -Force $Output).FullName
$hostDir = (New-Item -ItemType Directory -Force (Join-Path $outputRoot 'runner')).FullName
$source = Get-Content (Join-Path $PSScriptRoot '../preview-split-20261117/split-fixture.cs.txt') -Raw
$marker = 'if (tabs.Owner(key) != TabSide.Right) throw new Exception("Preview merge failed");'
$sample = Get-Content (Join-Path $PSScriptRoot 'corner-sample.cs.txt') -Raw
if ($AdditionalSample) { $sample += [Environment]::NewLine + (Get-Content -LiteralPath $AdditionalSample -Raw) }
if (!$source.Contains($marker)) { throw 'Missing preview merge in the base fixture.' }
$source.Replace($marker, "$marker`n$sample") | Set-Content (Join-Path $hostDir 'Program.cs')
@'
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType><TargetFramework>net10.0-windows</TargetFramework><UseWPF>true</UseWPF>
    <ImplicitUsings>enable</ImplicitUsings><Nullable>enable</Nullable>
  </PropertyGroup>
  <ItemGroup>
    <Reference Include="TeXeed"><HintPath>$(ReleaseDir)/TeXeed.dll</HintPath></Reference>
    <Reference Include="TeXeed.Core"><HintPath>$(ReleaseDir)/TeXeed.Core.dll</HintPath></Reference>
  </ItemGroup>
</Project>
'@ | Set-Content (Join-Path $hostDir 'GridPerf.csproj')
$reference = (Resolve-Path $ReleaseDirectory[0]).Path
dotnet build $hostDir -c Release "-p:ReleaseDir=$reference"
if ($LASTEXITCODE) { throw 'Could not build the WPF fixture.' }
foreach ($dir in $ReleaseDirectory) {
    $release = (Resolve-Path $dir).Path
    $run = (New-Item -ItemType Directory -Force (Join-Path $outputRoot (Split-Path $release -Leaf))).FullName
    Get-ChildItem $release -File | Copy-Item -Destination $run -Force
    Copy-Item -LiteralPath (Join-Path $release 'Assets'),(Join-Path $release 'Themes') -Destination $run -Recurse -Force
    Copy-Item (Join-Path $hostDir 'bin/Release/net10.0-windows/GridPerf.dll') -Destination $run
    dotnet exec --runtimeconfig "$run/TeXeed.runtimeconfig.json" --depsfile "$run/TeXeed.deps.json" "$run/GridPerf.dll" "$run/result" "$outputRoot/project" $repo > "$run/performance.log"
    if ($LASTEXITCODE) { throw "Measurement failed for $release." }
}
