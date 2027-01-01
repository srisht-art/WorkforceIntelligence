param([string]$User = 'postgres', [string]$Server = 'localhost', [int]$Port = 5432)
. "$PSScriptRoot\common.ps1"
$dump = Find-PgTool 'pg_dump'; $restore = Find-PgTool 'pg_restore'
if (-not $dump -or -not $restore) { Write-Host 'pg_dump or pg_restore not found' -ForegroundColor Red; return }
$db = Read-Host 'Database to back up (your MAIN database)'
$file = Join-Path $Out ("backup_{0}_{1}.dump" -f $db, (Get-Date -Format yyyyMMdd_HHmm))
& $dump -h $Server -p $Port -U $User -d $db -F c -f $file
if ($LASTEXITCODE -ne 0) { Write-Host 'BACKUP FAILED' -ForegroundColor Red; return }
& $restore --list $file | Out-Null
if ($LASTEXITCODE -eq 0) { Write-Host "Backup OK and readable: $file" -ForegroundColor Green }
else { Write-Host 'Backup file cannot be read' -ForegroundColor Red }
