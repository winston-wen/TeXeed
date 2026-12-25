# Start a new Markdown build. Tests, CI and packaging reuse its project version.
[CmdletBinding(SupportsShouldProcess)]
param()
$ErrorActionPreference = 'Stop'
$project = Join-Path $PSScriptRoot '../src/TeXeed.App/TeXeed.App.csproj'
$source = [IO.File]::ReadAllText($project)
$match = [regex]::Match($source, '<Version>0\.7\.(\d+)</Version>')
if (!$match.Success) { throw 'Expected a 0.7.x project version.' }
$next = "0.7.$([int]$match.Groups[1].Value + 1)"
if ($PSCmdlet.ShouldProcess($project, "Build TeXeed $next")) {
    [IO.File]::WriteAllText($project, $source.Replace($match.Value, "<Version>$next</Version>"))
    dotnet restore (Join-Path $PSScriptRoot '../../TeXeed.slnx') -r win-x64 --locked-mode -m:1
    if ($LASTEXITCODE) { throw 'Locked restore failed.' }
    dotnet build $project -c Release --no-restore -m:1
    if ($LASTEXITCODE) { throw "Build $next failed." }
}
