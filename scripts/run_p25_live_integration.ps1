# =============================================================================
# P2-5 Live PostgreSQL Integration Runner (Disposable Clone)
# =============================================================================

$ErrorActionPreference = "Stop"

$pgBin   = "C:\Program Files\PostgreSQL\19\bin"
$pgHost  = "127.0.0.1"
$pgPort  = 5432
$pgUser  = "postgres"
$srcDb   = "workforce_intelligence_scratch"
$cloneDb = "wi_p25_int_" + (Get-Date -Format "yyyyMMdd_HHmmss")

$hadPgPassword = Test-Path Env:PGPASSWORD
$origPgPassword = if ($hadPgPassword) { $env:PGPASSWORD } else { $null }
$hadWiDbPassword = Test-Path Env:WI_DB_PASSWORD
$origWiDbPassword = if ($hadWiDbPassword) { $env:WI_DB_PASSWORD } else { $null }

$secPass = Read-Host "Enter PostgreSQL password for '$pgUser'" -AsSecureString
$bstr = [IntPtr]::Zero
try {
    $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secPass)
    $env:PGPASSWORD = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
    $env:WI_DB_PASSWORD = $env:PGPASSWORD
}
finally {
    if ($bstr -ne [IntPtr]::Zero) {
        [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
    $secPass.Dispose()
}

$createdClone = $false

try {
    $actualDb = & "$pgBin\psql.exe" -h $pgHost -p $pgPort -U $pgUser -d $srcDb -tAc "SELECT current_database();"
    if ($LASTEXITCODE -ne 0 -or $actualDb.Trim() -ne $srcDb) { throw "Source DB identity check failed: $actualDb" }

    & "$pgBin\createdb.exe" -h $pgHost -p $pgPort -U $pgUser -T $srcDb $cloneDb
    if ($LASTEXITCODE -ne 0) { throw "createdb failed." }
    $createdClone = $true

    $env:WI_P25_CLONE_DB = $cloneDb
    .\.venv\Scripts\python.exe -m pytest tests/integration/test_p2_live_scratch.py --basetemp=.pytest_tmp -v
    if ($LASTEXITCODE -ne 0) { throw "P2-5 integration tests failed with exit code $LASTEXITCODE" }
}
finally {
    Remove-Item Env:WI_P25_CLONE_DB -ErrorAction SilentlyContinue
    if ($createdClone) {
        & "$pgBin\dropdb.exe" -h $pgHost -p $pgPort -U $pgUser $cloneDb
        $still = & "$pgBin\psql.exe" -h $pgHost -p $pgPort -U $pgUser -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname = '$cloneDb';"
        if ($still -eq "1") { Write-Error "CLEANUP FAILED: '$cloneDb' still exists!" }
        else { Write-Host "Cleanup verified: '$cloneDb' removed." }
    }
    if ($hadPgPassword) { $env:PGPASSWORD = $origPgPassword } else { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
    if ($hadWiDbPassword) { $env:WI_DB_PASSWORD = $origWiDbPassword } else { Remove-Item Env:WI_DB_PASSWORD -ErrorAction SilentlyContinue }
}
