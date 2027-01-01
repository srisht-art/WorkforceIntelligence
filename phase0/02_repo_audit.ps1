. "$PSScriptRoot\common.ps1"
Set-Location $RepoRoot
git rev-parse --is-inside-work-tree 2>$null | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host "This folder is not a Git repository: $RepoRoot" -ForegroundColor Red; return }

$risky = '(^|/)\.env$|\.csv$|\.pbix$|\.abf$|\.dump$|\.backup$|localSettings\.json$'
$r = @("Repo audit $(Get-Date -Format s)", "", "## Branch", (git branch --show-current))
$r += "", "## Uncommitted changes"; $r += git status --short
$r += "", "## Last 15 commits";    $r += git log --oneline -15
$r += "", "## Remotes";            $r += (git remote -v) -replace '//[^/@]+@', '//'
$r += "", "## Risky files tracked now"
$r += @(git ls-files | Where-Object { $_ -match $risky })
$r += "", "## Risky files anywhere in history"
$r += @(git log --all --name-only --pretty=format: | Where-Object { $_ -match $risky } | Sort-Object -Unique)
$r += "", "## Tracked files";      $r += git ls-files
$r | Set-Content (Join-Path $Out '02_repo.txt') -Encoding UTF8
Write-Host "Written: phase0\output\02_repo.txt"
