$ErrorActionPreference = "Stop"

$Psql = "C:\Program Files\PostgreSQL\19\bin\psql.exe"
if (-not (Test-Path $Psql)) {
    throw "psql executable not found at: $Psql"
}

$hadPgPassword = Test-Path Env:PGPASSWORD
$origPgPassword = if ($hadPgPassword) { $env:PGPASSWORD } else { $null }
$hadWiDbPassword = Test-Path Env:WI_DB_PASSWORD
$origWiDbPassword = if ($hadWiDbPassword) { $env:WI_DB_PASSWORD } else { $null }

if (-not $env:WI_DB_PASSWORD) {
    $sec = Read-Host "Enter PostgreSQL password for postgres" -AsSecureString
    $bstr = [IntPtr]::Zero
    try {
        $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
        $env:WI_DB_PASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
    }
    finally {
        if ($bstr -ne [IntPtr]::Zero) {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
        }
        $sec.Dispose()
    }
}

$env:PGPASSWORD = $env:WI_DB_PASSWORD
$ts = Get-Date -Format "yyyyMMdd_HHmmss"
$cloneDb = "wi_p26_e2e_$ts"

Write-Host "Creating disposable clone $cloneDb from workforce_intelligence_scratch..."
& $Psql -h 127.0.0.1 -p 5432 -U postgres -d postgres -v ON_ERROR_STOP=1 -c "CREATE DATABASE $cloneDb TEMPLATE workforce_intelligence_scratch;"
if ($LASTEXITCODE -ne 0) { throw "Failed to create disposable clone $cloneDb" }

$testExit = 1
try {
    $env:WI_P26_CLONE_DB = $cloneDb
    .venv\Scripts\python.exe -m pytest tests/integration/test_p26_e2e_scratch.py --basetemp=.pytest_tmp -v
    $testExit = $LASTEXITCODE
}
finally {
    Write-Host "Dropping disposable clone $cloneDb..."
    & $Psql -h 127.0.0.1 -p 5432 -U postgres -d postgres -v ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$cloneDb' AND pid <> pg_backend_pid();" | Out-Null
    & $Psql -h 127.0.0.1 -p 5432 -U postgres -d postgres -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS $cloneDb;"
    $exists = & $Psql -h 127.0.0.1 -p 5432 -U postgres -d postgres -tAc "SELECT count(*) FROM pg_database WHERE datname = '$cloneDb';"
    if ($exists.Trim() -ne "0") {
        throw "Cleanup verification failed: $cloneDb still exists!"
    }
    Write-Host "Cleanup verified: $cloneDb removed."
    Remove-Item Env:WI_P26_CLONE_DB -ErrorAction SilentlyContinue
    if ($hadPgPassword) { $env:PGPASSWORD = $origPgPassword } else { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
    if ($hadWiDbPassword) { $env:WI_DB_PASSWORD = $origWiDbPassword } else { Remove-Item Env:WI_DB_PASSWORD -ErrorAction SilentlyContinue }
}

exit $testExit
