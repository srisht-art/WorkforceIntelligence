param([switch]$All)
. "$PSScriptRoot\common.ps1"
Set-Location $RepoRoot
$py = Join-Path $RepoRoot '.venv\Scripts\python.exe'
if (-not (Test-Path $py)) { $py = 'python' }
if ($All) { $pyArgs = @('-m','pytest','-q') }
elseif (Test-Path 'tests\unit') { $pyArgs = @('-m','pytest','tests\unit','-q') }
else {
    Write-Host 'No tests\unit folder, so tests are only listed, not run.' -ForegroundColor Yellow
    $pyArgs = @('-m','pytest','--collect-only','-q')
}
$result = & $py @pyArgs 2>&1 | ForEach-Object { "$_" }
$result | Set-Content (Join-Path $Out '04_tests.txt') -Encoding UTF8
$result
