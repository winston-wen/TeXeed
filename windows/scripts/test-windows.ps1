#Requires -Version 7.2
param(
    [ValidateSet('Core','Reading','Workspace','Formula','Full','Browser')]
    [string]$Suite
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$failed = [Collections.Generic.List[string]]::new()
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$results = "artifacts/windows-tests/$Suite-$([guid]::NewGuid().ToString('N').Substring(0,8))"

function Invoke-Check([string]$Name, [string]$Program, [string[]]$Arguments) {
    $dir = New-Item -Path "$results/$Name" -ItemType Directory -Force
    Write-Host "::group::$Name"
    try {
        & $Program @Arguments 2>&1 | Tee-Object -FilePath "$dir/test.log"
        if ($LASTEXITCODE -ne 0) { throw "exit code $LASTEXITCODE" }
    } catch {
        $failed.Add($Name)
        Write-Host "::error title=${Name}::$Name failed ($($_.Exception.Message)). See $dir/test.log"
    } finally {
        Write-Host '::endgroup::'
    }
}

function Invoke-WpfCheck([string]$Mode, [switch]$Offscreen) {
    $name = if ($Mode) { $Mode.TrimStart('-') } else { 'full-ui' }
    $options = @('run', '--project', 'windows/tests/TeXeed.AppTests', '-c', 'Release', '--no-build', '--')
    if ($Mode) { $options += $Mode }
    if ($Offscreen) { $options += '--offscreen' }
    Invoke-Check $name dotnet ($options + @('--output', "$results/$name"))
}

function Invoke-BrowserChecks {
    $deps = Join-Path $root '.tools/browser-tests'
    npm.cmd install --prefix $deps --no-save --ignore-scripts --no-audit --no-fund playwright@1.62.1
    if ($LASTEXITCODE) { throw 'Playwright setup failed' }
    $env:TEXEED_PLAYWRIGHT_PATH = Join-Path $deps 'node_modules/playwright'
    $chrome = Join-Path $env:ProgramFiles 'Google/Chrome/Application/chrome.exe'
    if (Test-Path -LiteralPath $chrome) { $env:TEXEED_BROWSER_PATH = $chrome }
    else {
        $env:TEXEED_BROWSER_PATH = $null
        node (Join-Path $env:TEXEED_PLAYWRIGHT_PATH 'cli.js') install chromium
        if ($LASTEXITCODE) { throw 'Chromium setup failed' }
    }
    $env:TEXEED_INLINE_WRAP_OUTPUT = "$results/inline-math-wrap-browser"
    $env:TEXEED_ANNOTATION_FOCUS_SCREENSHOT = "$results/annotation-popup-browser/annotation-focus.png"
    $env:TEXEED_READER_CHROME_SCREENSHOTS = "$results/reader-chrome-browser"
    foreach ($name in @(
        'preview'
        'turn-metadata'
        'tabs'
        'settings-login-browser'
        'composer-grid-browser'
        'source-link-browser'
        'active-source-browser'
        'saved-answers'
        'answer-headings'
        'branching-references-browser'
        'branching-followups-browser'
        'turn-revision-browser'
        'turn-fold-browser'
        'scroll-restore-browser'
        'equation-reference-browser'
        'inline-math-wrap-browser'
        'annotation-popup-browser'
        'live-annotation-turns-browser'
        'reader-chrome-browser'
        'compression-progress-browser'
        'lazy-conversations-browser'
    )) {
        Invoke-Check $name node @("prototypes/ai-chat-v02/$name.test.cjs")
    }
}

# A separate process per group keeps tool paths, test profiles and failures independent.
if (!$Suite) {
    foreach ($group in 'Core','Reading','Workspace','Formula','Full','Browser') {
        & pwsh -NoProfile -File $PSCommandPath -Suite $group
        if ($LASTEXITCODE) { $failed.Add($group) }
    }
} else {
    Push-Location $root
    try {
        if ($Suite -ne 'Browser') {
            dotnet restore TeXeed.slnx -r win-x64 --locked-mode -m:1
            if ($LASTEXITCODE) { throw 'Locked restore failed' }
            $target = if ($Suite -eq 'Core') { 'TeXeed.slnx' } else { 'windows/tests/TeXeed.AppTests/TeXeed.AppTests.csproj' }
            dotnet build $target -c Release --no-restore -m:1
            if ($LASTEXITCODE) { throw 'Release build failed' }
            if ($Suite -ne 'Core') { & ./windows/scripts/setup-test-tex.ps1 -Formula:($Suite -eq 'Formula') }
        }
        switch ($Suite) {
            Core {
                foreach ($project in 'TeXeed.Tests', 'TeXeed.EditorTests', 'TeXeed.PdfTests') {
                    Invoke-Check $project dotnet @('run','--project',"windows/tests/$project",'-c','Release','--no-build')
                }
                Invoke-Check release-automation pwsh @('-NoProfile','-File','./windows/tests/release-automation.ps1')
            }
            Reading {
                Invoke-WpfCheck '--ai-settings-login-only'
                Invoke-WpfCheck '--ai-context-compression-only'
                Invoke-WpfCheck '--ai-magpie-agent-only' -Offscreen
                Invoke-WpfCheck '--welcome-only'
                Invoke-WpfCheck '--ai-annotation-targets' -Offscreen
                Invoke-WpfCheck '--svg-preview-only'
                Invoke-WpfCheck '--gif-preview-only'
                Invoke-WpfCheck '--markdown-table-transfer-only'
                Invoke-WpfCheck '--markdown-document-only'
                Invoke-WpfCheck '--ai-wheel-bounce-only'
                Invoke-WpfCheck '--ai-table-wheel-only'
                Invoke-WpfCheck '--drag-scroll-only'
                Invoke-WpfCheck '--bidirectional-follow-only'
                Invoke-WpfCheck '--ai-control-viewport-offscreen'
                Invoke-WpfCheck '--ai-long-form-viewport-only' -Offscreen
                Invoke-WpfCheck '--ai-reader-resize-only' -Offscreen
                Invoke-WpfCheck '--ai-inline-axis-only' -Offscreen
                Invoke-WpfCheck '--ai-inline-wrap-only' -Offscreen
                Invoke-WpfCheck '--ai-formula-cjk-only' -Offscreen
                Invoke-WpfCheck '--ai-presentation-only' -Offscreen
                Invoke-WpfCheck '--ai-annotation-focus-only' -Offscreen
                Invoke-WpfCheck '--ai-live-layout-only' -Offscreen
                Invoke-WpfCheck '--ai-retry-only' -Offscreen
                Invoke-WpfCheck '--word-wrap-only'
                Invoke-WpfCheck '--edit-history-performance-only'
                Invoke-WpfCheck '--editor-emoji-only' -Offscreen
                Invoke-WpfCheck '--ai-heading-prompt-only' -Offscreen
            }
            Workspace {
                Invoke-WpfCheck '--file-priority-only'
                Invoke-WpfCheck '--ai-turn-fold-only'
                Invoke-WpfCheck '--ai-source-link-only' -Offscreen
                Invoke-WpfCheck '--mixed-dock-only'
                Invoke-WpfCheck '--mixed-dock-rows-only'
                Invoke-WpfCheck '--preview-grid-only'
                Invoke-WpfCheck '--pdf-temporary-colors-only'
                Invoke-WpfCheck '--preview-close-restore-only' -Offscreen
                Invoke-WpfCheck '--ai-eqref-only' -Offscreen
                Invoke-WpfCheck '--ai-branches-only'
                Invoke-WpfCheck '--ai-revision-source-only' -Offscreen
                Invoke-WpfCheck '--ai-revision-inline-math-only' -Offscreen
                Invoke-WpfCheck '--ai-inline-math-repair-request-only' -Offscreen
                Invoke-WpfCheck '--ai-revision-agent-only' -Offscreen
                Invoke-WpfCheck '--ai-revision-table-only' -Offscreen
                Invoke-WpfCheck '--ai-turn-input-only' -Offscreen
                Invoke-WpfCheck '--ai-follow-up-panel-offscreen'
                Invoke-WpfCheck '--revision-editor-only' -Offscreen
                Invoke-WpfCheck '--ai-relations-surface-only' -Offscreen
                Invoke-WpfCheck '--ai-history-only' -Offscreen
                Invoke-WpfCheck '--ai-history-placement' -Offscreen
                Invoke-WpfCheck '--workspace-safety' -Offscreen
                Invoke-WpfCheck '--new-markdown-only' -Offscreen
                Invoke-WpfCheck '--workspace-restore-only' -Offscreen
                Invoke-WpfCheck '--ai-lazy-storage-only'
                Invoke-WpfCheck '--tab-cycle-only'
            }
            Formula {
                Invoke-WpfCheck '--pdf-export-only' -Offscreen
                Invoke-WpfCheck '--inline-code-ink' -Offscreen
                Invoke-WpfCheck '--markdown-formulas-only'
                Invoke-WpfCheck '--markdown-formula-keys-only'
                Invoke-WpfCheck '--ai-compact-only' -Offscreen
                Invoke-WpfCheck '--ai-annotations-only' -Offscreen
                Invoke-WpfCheck '--ai-async-layout-only'
            }
            Full { Invoke-WpfCheck }
            Browser { Invoke-BrowserChecks }
        }
    } finally { Pop-Location }
}

if ($failed.Count) { throw "Failed checks in $results — $($failed -join ', ')" }
Write-Host "Windows checks passed $Suite"
