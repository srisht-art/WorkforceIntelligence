param([switch]$Apply)
. "$PSScriptRoot\common.ps1"
Set-Location $RepoRoot
$tag = if ($Apply) { 'CREATE' } else { 'WOULD CREATE' }
$dirs = 'data\raw','database\migrations','database\views','database\roles','database\tests',
 'src\workforce\ingest','src\workforce\validate','src\workforce\transform','src\workforce\publish','src\workforce\refresh',
 'tests\unit','tests\integration','powerbi','tools','docs\decisions','docs\screenshots'
foreach ($d in $dirs) {
    if (-not (Test-Path $d)) {
        Write-Host "$tag folder $d"
        if ($Apply) {
            New-Item -ItemType Directory -Path $d -Force | Out-Null
            New-Item -ItemType File -Path (Join-Path $d '.gitkeep') | Out-Null
        }
    }
}
$files = @{ '.env.example' = 'env.example'; 'data\README.md' = 'data_README.md' }
if (-not (Test-Path 'pyproject.toml')) { $files['requirements.txt'] = 'requirements.txt' }
foreach ($target in $files.Keys) {
    if (-not (Test-Path $target)) {
        Write-Host "$tag file $target"
        if ($Apply) {
            $parent = Split-Path -Parent $target
            if ($parent -and -not (Test-Path $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
            Copy-Item (Join-Path $PSScriptRoot "templates\$($files[$target])") $target
        }
    }
}
$have = @(); if (Test-Path '.gitignore') { $have = @(Get-Content '.gitignore') }
$missing = @(Get-Content (Join-Path $PSScriptRoot 'templates\gitignore-additions.txt') | Where-Object { $have -notcontains $_ })
foreach ($line in $missing) { Write-Host "$tag ignore rule $line" }
if ($Apply -and $missing.Count) { Add-Content -Path '.gitignore' -Value (@('', '# Phase 0') + $missing) }
if (-not $Apply) { Write-Host "`nPreview only. Nothing changed. Run again with -Apply to make these." -ForegroundColor Yellow }
