# =============================================================================
# M05 Two-Session Concurrency Test Script
# Purpose:  Verify uq_refresh_one_in_progress_per_model across two independent
#           PostgreSQL 19 sessions on a disposable clone of
#           workforce_intelligence_scratch.
# Safety:   Never touches workforce_intelligence_dev or modifies
#           workforce_intelligence_scratch. Never hardcodes or logs passwords.
# =============================================================================

$ErrorActionPreference = "Stop"

$pgBin   = "C:\Program Files\PostgreSQL\19\bin"
$pgHost  = "127.0.0.1"
$pgPort  = 5432
$pgUser  = "postgres"
$srcDb   = "workforce_intelligence_scratch"
$cloneDb = "wi_m05_conc_" + (Get-Date -Format "yyyyMMdd_HHmmss")
$logDir  = Join-Path $PSScriptRoot "..\database\review\logs"
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

$logA = Join-Path $logDir "m05_conc_session_a.log"
$logB = Join-Path $logDir "m05_conc_session_b.log"

if (-not (Test-Path "$pgBin\psql.exe")) {
    throw "PostgreSQL 19 psql.exe not found at $pgBin"
}

$hadPgPassword = Test-Path Env:PGPASSWORD
$origPgPassword = if ($hadPgPassword) { $env:PGPASSWORD } else { $null }

# Secure interactive credential handling (never hardcoded or logged)
$secPass = Read-Host "Enter PostgreSQL password for user '$pgUser'" -AsSecureString
$bstr = [IntPtr]::Zero
try {
    $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secPass)
    $env:PGPASSWORD = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
}
finally {
    if ($bstr -ne [IntPtr]::Zero) {
        [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
    $secPass.Dispose()
}

$createdClone = $false

try {
    # 1. Verify disposable database does not already exist
    $exists = & "$pgBin\psql.exe" -h $pgHost -p $pgPort -U $pgUser -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname = '$cloneDb';"
    if ($LASTEXITCODE -ne 0) { throw "Authentication or connection failed." }
    if ($exists -eq "1") { throw "Database '$cloneDb' already exists. Stopping." }

    # 2. Clone workforce_intelligence_scratch
    Write-Host "Cloning $srcDb -> $cloneDb ..."
    & "$pgBin\createdb.exe" -h $pgHost -p $pgPort -U $pgUser -T $srcDb $cloneDb
    if ($LASTEXITCODE -ne 0) { throw "createdb failed." }
    $createdClone = $true

    # 3. Seed valid eligible snapshot, manifest, and active_snapshot_pointer
    $seedSql = @"
\set ON_ERROR_STOP on
BEGIN;
INSERT INTO wi_ingest.ingestion_batch (source_filename, source_checksum_sha256, file_size_bytes, record_count_raw, ingested_by)
VALUES ('m05_conc.csv', repeat('a', 64), 100, 1, 'm05_conc_test');

INSERT INTO wi_process.processing_job (batch_id, git_commit_hash, validation_config_version, idempotency_key, job_status, completed_at)
VALUES (currval('wi_ingest.ingestion_batch_batch_id_seq'), repeat('b', 40), 'v1', repeat('c', 64), 'SUCCESS', now());

UPDATE wi_audit.processing_lock
SET is_locked = TRUE, locked_by = 'm05_conc_test', operation_type = 'PUBLISH', locked_at = now()
WHERE lock_id = 1 AND is_locked = FALSE;

INSERT INTO wi_pub.published_snapshot (job_id, batch_id)
VALUES (currval('wi_process.processing_job_job_id_seq'), currval('wi_ingest.ingestion_batch_batch_id_seq'));

INSERT INTO wi_pub.publication_manifest (snapshot_id, source_version_ref, processing_version_ref, reporting_dataset_version, validation_outcome, privacy_validation_outcome, canonical_content_hash)
VALUES (currval('wi_pub.published_snapshot_snapshot_id_seq'), 's1', 'p1', 'r1', 'PASSED', 'PASSED', repeat('a', 64));

UPDATE wi_pub.published_snapshot
SET is_eligible_for_reporting = TRUE
WHERE snapshot_id = currval('wi_pub.published_snapshot_snapshot_id_seq');

INSERT INTO wi_pub.active_snapshot_pointer (pointer_id, active_snapshot_id, updated_by)
VALUES (1, currval('wi_pub.published_snapshot_snapshot_id_seq'), 'm05_conc_test');

UPDATE wi_audit.processing_lock
SET is_locked = FALSE, locked_by = NULL, operation_type = NULL, locked_at = NULL
WHERE lock_id = 1;
COMMIT;
"@
    $seedSql | & "$pgBin\psql.exe" -h $pgHost -p $pgPort -U $pgUser -d $cloneDb -v ON_ERROR_STOP=1
    if ($LASTEXITCODE -ne 0) { throw "Fixture seeding failed." }

    # 4. Run two genuinely independent psql sessions
    $sqlA = @"
\set ON_ERROR_STOP on
\timing on
SELECT clock_timestamp() AS session_a_start;
BEGIN;
INSERT INTO wi_pub.refresh_control (semantic_model_id, snapshot_id)
SELECT 'test_conc_model_a', active_snapshot_id FROM wi_pub.active_snapshot_pointer WHERE pointer_id = 1;
SELECT pg_sleep(3);
COMMIT;
SELECT clock_timestamp() AS session_a_end;
"@

    $sqlB = @"
\set VERBOSITY verbose
\timing on
SELECT clock_timestamp() AS session_b_start;
SET lock_timeout = '10s';
INSERT INTO wi_pub.refresh_control (semantic_model_id, snapshot_id)
SELECT 'test_conc_model_a', active_snapshot_id FROM wi_pub.active_snapshot_pointer WHERE pointer_id = 1;
SELECT clock_timestamp() AS session_b_end;
"@

    $tmpA = Join-Path $env:TEMP "m05_conc_a.sql"
    $tmpB = Join-Path $env:TEMP "m05_conc_b.sql"
    Set-Content -Path $tmpA -Value $sqlA -Encoding UTF8
    Set-Content -Path $tmpB -Value $sqlB -Encoding UTF8

    $procA = Start-Process -FilePath "$pgBin\psql.exe" -ArgumentList "-h $pgHost -p $pgPort -U $pgUser -d $cloneDb -f `"$tmpA`"" -RedirectStandardOutput $logA -RedirectStandardError "$logA.err" -PassThru -NoNewWindow
    $null = $procA.Handle
    Start-Sleep -Seconds 1
    $procB = Start-Process -FilePath "$pgBin\psql.exe" -ArgumentList "-h $pgHost -p $pgPort -U $pgUser -d $cloneDb -f `"$tmpB`"" -RedirectStandardOutput $logB -RedirectStandardError "$logB.err" -PassThru -NoNewWindow
    $null = $procB.Handle

    $procA.WaitForExit()
    $procB.WaitForExit()
    $procA.Refresh()
    $procB.Refresh()

    Write-Host "Session A exit code: $($procA.ExitCode)"
    Write-Host "Session B exit code: $($procB.ExitCode)"

    $errB = Get-Content "$logB.err" -Raw
    if ($errB -match "23505" -and $errB -match "uq_refresh_one_in_progress_per_model") {
        Write-Host "PASS: Session B blocked and rejected with SQLSTATE 23505 (uq_refresh_one_in_progress_per_model)."
    } else {
        Write-Warning "FAIL: Expected SQLSTATE 23505 on uq_refresh_one_in_progress_per_model not observed in Session B."
    }
}
finally {
    if ($createdClone) {
        Write-Host "Dropping disposable clone $cloneDb ..."
        & "$pgBin\dropdb.exe" -h $pgHost -p $pgPort -U $pgUser $cloneDb
        $stillExists = & "$pgBin\psql.exe" -h $pgHost -p $pgPort -U $pgUser -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname = '$cloneDb';"
        if ($stillExists -eq "1") {
            Write-Error "CLEANUP FAILED: Disposable database '$cloneDb' still exists!"
        } else {
            Write-Host "Cleanup verified: '$cloneDb' removed."
        }
    }
    # Restore or remove temporary credential env var in finally
    if ($hadPgPassword) { $env:PGPASSWORD = $origPgPassword } else { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
}
