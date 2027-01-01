$ErrorActionPreference = 'Continue'
$RepoRoot = Split-Path -Parent $PSScriptRoot
$Out = Join-Path $PSScriptRoot 'output'
if (-not (Test-Path $Out)) { New-Item -ItemType Directory -Path $Out | Out-Null }
$ignore = Join-Path $Out '.gitignore'
if (-not (Test-Path $ignore)) { Set-Content -Path $ignore -Value '*' -Encoding ASCII }

function Find-PgTool($name) {
    $cmd = Get-Command $name -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $hit = Get-ChildItem "C:\Program Files\PostgreSQL\*\bin\$name.exe" -ErrorAction SilentlyContinue |
        Sort-Object { [int]($_.Directory.Parent.Name -replace '\D','') } -Descending |
        Select-Object -First 1
    if ($hit) { return $hit.FullName }
    return $null
}
