# Keep the test compilers in the checkout, independent of installed TeX distributions.
param([switch]$Formula)
$ErrorActionPreference = 'Stop'
$tools = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) '.tools'
$archives = New-Item -Path "$tools/test-archives" -ItemType Directory -Force

function Get-TestArchive([string]$File, [string]$Url, [string]$Sha256) {
    $path = Join-Path $archives.FullName $File
    if (!(Test-Path -LiteralPath $path) -or (Get-FileHash -LiteralPath $path).Hash -ne $Sha256) {
        & curl.exe --fail --silent --show-error --location --retry 3 --retry-all-errors --connect-timeout 20 --max-time 240 --output "$path.part" $Url
        if ($LASTEXITCODE) { throw "Download failed for $Url" }
        if ((Get-FileHash -LiteralPath "$path.part").Hash -ne $Sha256) { throw "Invalid SHA256 for $File" }
        Move-Item -LiteralPath "$path.part" -Destination $path -Force
    }
    return $path
}

if (!$Formula) {
    $exe = "$tools/tectonic/tectonic.exe"
    $digest = '99ffcfdbf1ebf8bdda9e791942e3d06aedb12463fddc33f07de6f5211c8bf08d'
    if (!(Test-Path -LiteralPath $exe) -or (Get-FileHash -LiteralPath $exe).Hash -ne $digest) {
        $zip = Get-TestArchive 'tectonic.zip' 'https://github.com/tectonic-typesetting/tectonic/releases/download/tectonic%400.17.0/tectonic-0.17.0-x86_64-pc-windows-msvc.zip' 'f61ce51f0b0ade1015b7de7ef368541c5424e9756ecbd0d7af97d6d48030845f'
        Expand-Archive -LiteralPath $zip -DestinationPath "$tools/tectonic" -Force
        if ((Get-FileHash -LiteralPath $exe).Hash -ne $digest) { throw 'Unexpected Tectonic executable' }
    }
    & $exe --version
    if ($LASTEXITCODE) { throw 'Tectonic failed to start' }
    return
}

# ChatTexRenderer converts an AMS LaTeX document to DVI and then to SVG.
# TinyTeX-1 supplies latex and the fonts. The frozen TeX Live archive supplies dvisvgm.
$tiny = Get-TestArchive 'tinytex-1.exe' 'https://github.com/rstudio/tinytex-releases/releases/download/v2026.12.04/TinyTeX-1-windows-v2026.12.04.exe' '2b2293bfbdf03557b5a680f32a6aaee7f35ec9653a776c4e215522b83155e8c0'
$dvi = Get-TestArchive 'dvisvgm.tar.xz' 'https://ftp.math.utah.edu/pub/tex/historic/systems/texlive/2025/tlnet-final/archive/dvisvgm.windows.tar.xz' '97bfb32df3f8147b277f9c952432bedc2950c1999878fc1881091f0404498cd7'
$root = "$tools/test-tex"
& "$env:ProgramFiles/7-Zip/7z.exe" x $tiny "-o$root" -y -bso0
if ($LASTEXITCODE) { throw 'Could not extract TinyTeX' }
& tar.exe -xf $dvi -C "$root/TinyTeX" bin/windows/dvisvgm.exe
if ($LASTEXITCODE) { throw 'Could not extract dvisvgm' }
$bin = "$root/TinyTeX/bin/windows"
$env:PATH = "$bin;$env:PATH"
foreach ($tool in 'latex', 'pdflatex', 'dvisvgm') {
    & "$bin/$tool.exe" --version | Select-Object -First 1
    if ($LASTEXITCODE) { throw "Could not start $tool" }
}
