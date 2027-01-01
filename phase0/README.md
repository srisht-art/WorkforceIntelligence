# Phase 0: baseline and safety

Goal: know exactly what you have, and make it safe to change. No database data is modified.

## Before you start
1. Unzip into your existing project folder, so you get  <project>\phase0\
2. Open PowerShell in the project folder (not inside phase0).
3. Allow these scripts for this window only:

       Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
       Get-ChildItem .\phase0\*.ps1 | Unblock-File

## Steps

### 1. Check tools
    .\phase0\01_check_tools.ps1
Does: finds Git, Python, PostgreSQL tools and Power BI.
Why: a missing tool later looks like a code bug.
Expect: OK on every line. Power BI "False" can be wrong if installed elsewhere.

### 2. Audit the repository
    .\phase0\02_repo_audit.ps1
Does: lists changes, commits, remotes, tracked files and risky files. Read-only.
Why: data, passwords or Power BI cache must not reach GitHub.
Expect: both "Risky files" sections empty. If not, DO NOT PUSH. Send me the names;
adding a .gitignore line does not remove a file that is already committed.

### 3. Check the database
    .\phase0\03_db_check.ps1
Does: lists schemas, tables, views, roles and where employee numbers appear.
Runs in read-only mode. Why: confirms which migrations are really applied.
If your port or user differs:  .\phase0\03_db_check.ps1 -Port 5433 -User myuser
You may be asked for the password twice.

### 4. Back up
    .\phase0\04_backup.ps1
Does: writes a dump of the database and checks that it can be read.
Why: a way back before M07. Reading the file is not a full restore test.
Never share or commit the .dump file: it contains the employee rows.

### 5. Run tests
    .\phase0\05_run_tests.ps1
Does: runs tests\unit only. If that folder does not exist, it only lists tests.
Why: a starting point, so we know whether a later change broke something.
Use -All only if your .env points to a scratch database, never the main one.
If pytest is missing:  python -m pip install pytest

### 6. Add missing folders (preview first)
    .\phase0\06_scaffold.ps1
    .\phase0\06_scaffold.ps1 -Apply
Does: creates only what is missing and appends missing ignore rules.
It does not move or overwrite your files.
Why: a predictable place for each file. If your repo already has a folder doing
the same job under another name, do not use -Apply; send me the preview.

### 7. Commit
    git status
    git add .gitignore phase0
    git add <any other new files you want, by name>
    git diff --cached --stat
    git commit -m "Phase 0: baseline checks and scaffold"
Why: a clean checkpoint. Push only after step 2 shows no risky files.

## Send me
- phase0\output\01_tools.txt, 02_repo.txt, 03_database.txt, 04_tests.txt
- Your latest PRD, and the M07 change request and migration
- The names of your main and scratch databases
Read the files before sending. No passwords, no .dump, no CSV.
