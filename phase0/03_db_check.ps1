param([string]$User = 'postgres', [string]$Server = 'localhost', [int]$Port = 5432)
. "$PSScriptRoot\common.ps1"
$psql = Find-PgTool 'psql'
if (-not $psql) { Write-Host 'psql not found' -ForegroundColor Red; return }
Write-Host 'Databases on this server (type the password when asked):'
& $psql -h $Server -p $Port -U $User -d postgres -At -c "SELECT datname FROM pg_database WHERE NOT datistemplate ORDER BY 1"
if ($LASTEXITCODE -ne 0) { return }
$db = Read-Host 'Type the name of your MAIN Workforce database'
& $psql -h $Server -p $Port -U $User -d $db -X -v ON_ERROR_STOP=1 -f "$PSScriptRoot\03_db_check.sql" -o (Join-Path $Out '03_database.txt')
if ($LASTEXITCODE -eq 0) { Write-Host 'Written: phase0\output\03_database.txt' }
else { Write-Host 'Check failed. Send me the error shown above.' -ForegroundColor Red }
