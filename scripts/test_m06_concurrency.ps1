# =============================================================================
# M06 Two-Session Concurrency Test Script
# Purpose:  Verify FOR SHARE locking in fn_guard_reporting_aggregates()
#           serializes aggregate writes against M05 eligibility transition
#           on a disposable clone of workforce_intelligence_scratch.
# Status:   REVIEW DRAFT — NOT EXECUTED
# =============================================================================

$ErrorActionPreference = "Stop"

$pgBin   = "C:\Program Files\PostgreSQL\19\bin"
$pgHost  = "127.0.0.1"
$pgPort  = 5432
$pgUser  = "postgres"
$srcDb   = "workforce_intelligence_scratch"
$cloneDb = "wi_m06_conc_" + (Get-Date -Format "yyyyMMdd_HHmmss")
$logDir  = Join-Path $PSScriptRoot "..\database\review\logs"
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

$logA = Join-Path $logDir "m06_conc_session_a.log"
$logB = Join-Path $logDir "m06_conc_session_b.log"

$hadPgPassword = Test-Path Env:PGPASSWORD
$origPgPassword = if ($hadPgPassword) { $env:PGPASSWORD } else { $null }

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
    $exists = & "$pgBin\psql.exe" -h $pgHost -p $pgPort -U $pgUser -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname = '$cloneDb';"
    if ($LASTEXITCODE -ne 0) { throw "Authentication or connection failed." }
    if ($exists -eq "1") { throw "Database '$cloneDb' already exists. Stopping." }

    & "$pgBin\createdb.exe" -h $pgHost -p $pgPort -U $pgUser -T $srcDb $cloneDb
    if ($LASTEXITCODE -ne 0) { throw "createdb failed." }
    $createdClone = $true

    # Seed ineligible snapshot + PASSED/PASSED manifest
    $seedSql = @"
\set ON_ERROR_STOP on
BEGIN;
INSERT INTO wi_ingest.ingestion_batch (source_filename, source_checksum_sha256, file_size_bytes, record_count_raw, ingested_by)
VALUES ('m06_conc.csv', repeat('a', 64), 100, 1, 'm06_conc');
INSERT INTO wi_process.processing_job (batch_id, git_commit_hash, validation_config_version, idempotency_key, job_status, completed_at)
VALUES (currval('wi_ingest.ingestion_batch_batch_id_seq'), repeat('b', 40), 'v1', repeat('6', 64), 'SUCCESS', now());
UPDATE wi_audit.processing_lock SET is_locked = TRUE, locked_by = 'm06_conc', operation_type = 'PUBLISH', locked_at = now() WHERE lock_id = 1 AND is_locked = FALSE;
INSERT INTO wi_pub.published_snapshot (job_id, batch_id)
VALUES (currval('wi_process.processing_job_job_id_seq'), currval('wi_ingest.ingestion_batch_batch_id_seq'));
INSERT INTO wi_pub.publication_manifest (snapshot_id, source_version_ref, processing_version_ref, reporting_dataset_version, validation_outcome, privacy_validation_outcome, canonical_content_hash)
VALUES (currval('wi_pub.published_snapshot_snapshot_id_seq'), 's1', 'p1', 'r1', 'PASSED', 'PASSED', repeat('a', 64));
COMMIT;
"@
    $seedSql | & "$pgBin\psql.exe" -h $pgHost -p $pgPort -U $pgUser -d $cloneDb -v ON_ERROR_STOP=1
    if ($LASTEXITCODE -ne 0) { throw "Fixture seeding failed." }

    # Session A: inserts aggregate row (acquires FOR SHARE on published_snapshot) and holds 3s
    $sqlA = @"
\set ON_ERROR_STOP on
\timing on
SELECT clock_timestamp() AS session_a_start;
BEGIN;
INSERT INTO wi_report.agg_workforce_overview (snapshot_id, department, job_level, gender, age_band, headcount, attrition_yes_count, attrition_no_count, attrition_share_pct)
SELECT max(snapshot_id), 'Sales', 1, 'Female', 'A2', 20, 4, 16, 20.00 FROM wi_pub.published_snapshot;
SELECT pg_sleep(3);
COMMIT;
SELECT clock_timestamp() AS session_a_end;
"@

    # Session B: attempts eligibility flip (blocks on FOR SHARE until Session A commits)
    $sqlB = @"
\set ON_ERROR_STOP on
\timing on
SELECT clock_timestamp() AS session_b_start;
SET lock_timeout = '10s';
UPDATE wi_pub.published_snapshot SET is_eligible_for_reporting = TRUE
WHERE snapshot_id = (SELECT max(snapshot_id) FROM wi_pub.published_snapshot);
SELECT clock_timestamp() AS session_b_end;
"@

    $tmpA = Join-Path $env:TEMP "m06_conc_a.sql"
    $tmpB = Join-Path $env:TEMP "m06_conc_b.sql"
    Set-Content -Path $tmpA -Value $sqlA -Encoding UTF8
    Set-Content -Path $tmpB -Value $sqlB -Encoding UTF8

    $procA = Start-Process -FilePath "$pgBin\psql.exe" -ArgumentList "-h $pgHost -p $pgPort -U $pgUser -d $cloneDb -f `"$tmpA`"" -RedirectStandardOutput $logA -RedirectStandardError "$logA.err" -PassThru -NoNewWindow
    $null = $procA.Handle
    Start-Sleep -Seconds 1
    $procB = Start-Process -FilePath "$pgBin\psql.exe" -ArgumentList "-h $pgHost -p $pgPort -U $pgUser -d $cloneDb -f `"$tmpB`"" -RedirectStandardOutput $logB -RedirectStandardError "$logB.err" -PassThru -NoNewWindow
    $null = $procB.Handle

    $procA.WaitForExit(); $procB.WaitForExit()
    $procA.Refresh(); $procB.Refresh()

    Write-Host "Session A exit code: $($procA.ExitCode)"
    Write-Host "Session B exit code: $($procB.ExitCode)"
    if ($procA.ExitCode -ne 0) { throw "Session A failed with exit code $($procA.ExitCode). Err: $(Get-Content "$logA.err" -Raw)" }
    if ($procB.ExitCode -ne 0) { throw "Session B failed with exit code $($procB.ExitCode). Err: $(Get-Content "$logB.err" -Raw)" }

    # Verify final database state on disposable clone
    $finalState = & "$pgBin\psql.exe" -h $pgHost -p $pgPort -U $pgUser -d $cloneDb -tAc @"
SELECT ps.is_eligible_for_reporting::TEXT || '|' || count(a.snapshot_id)::TEXT
FROM wi_pub.published_snapshot ps
LEFT JOIN wi_report.agg_workforce_overview a
  ON a.snapshot_id = ps.snapshot_id
 AND a.department = 'Sales' AND a.job_level = 1 AND a.gender = 'Female' AND a.age_band = 'A2'
WHERE ps.snapshot_id = (SELECT max(snapshot_id) FROM wi_pub.published_snapshot)
GROUP BY ps.is_eligible_for_reporting;
"@
    if ($LASTEXITCODE -ne 0 -or $finalState -ne "true|1") {
        throw "Final state verification failed: expected 'true|1', got '$finalState'"
    }
    Write-Host "PASS: Final state verified ($finalState)."
}
finally {
    if ($createdClone) {
        & "$pgBin\dropdb.exe" -h $pgHost -p $pgPort -U $pgUser $cloneDb
        $stillExists = & "$pgBin\psql.exe" -h $pgHost -p $pgPort -U $pgUser -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname = '$cloneDb';"
        if ($stillExists -eq "1") { Write-Error "CLEANUP FAILED: '$cloneDb' still exists!" }
        else { Write-Host "Cleanup verified: '$cloneDb' removed." }
    }
    if ($hadPgPassword) { $env:PGPASSWORD = $origPgPassword } else { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue }
}
