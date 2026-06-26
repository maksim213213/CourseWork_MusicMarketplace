# ============================================================================
# setup_and_run.ps1  -  One-click setup & run for the Music Marketplace project
# Right-click this file -> "Run with PowerShell"
#   (or in PowerShell:  powershell -ExecutionPolicy Bypass -File setup_and_run.ps1)
# Finds psql automatically, creates the database if needed, runs every script.
# ============================================================================
$ErrorActionPreference = "Continue"   # native tools print to stderr; we check exit codes ourselves
Set-Location -Path $PSScriptRoot      # run from the project root (so data/ paths work)

Write-Host "=== Music Marketplace - setup & run ===" -ForegroundColor Cyan

# 1. Locate psql.exe
$psqlItem = Get-ChildItem "C:\Program Files\PostgreSQL\*\bin\psql.exe" -ErrorAction SilentlyContinue |
            Sort-Object FullName -Descending | Select-Object -First 1
if (-not $psqlItem) {
    Write-Host "ERROR: psql.exe not found under C:\Program Files\PostgreSQL\*\bin" -ForegroundColor Red
    Read-Host "Press Enter to exit"; exit 1
}
$psql     = $psqlItem.FullName
$bin      = Split-Path $psql
$createdb = Join-Path $bin "createdb.exe"
Write-Host ("Using PostgreSQL at: " + $bin) -ForegroundColor Green

# 2. Credentials (loaded from .env, KEY=VALUE lines)
$envFile = Join-Path $PSScriptRoot ".env"
if (-not (Test-Path $envFile)) {
    Write-Host "ERROR: .env not found next to this script." -ForegroundColor Red
    Read-Host "Press Enter to exit"; exit 1
}
Get-Content $envFile | ForEach-Object {
    $line = $_.Trim()
    if ($line -and -not $line.StartsWith("#") -and $line.Contains("=")) {
        $k, $v = $line.Split("=", 2)
        Set-Item -Path ("Env:" + $k.Trim()) -Value $v.Trim()
    }
}
$user = if ($env:PGUSER)     { $env:PGUSER }     else { "postgres" }
$db   = if ($env:PGDATABASE) { $env:PGDATABASE } else { "music_store" }
# $env:PGPASSWORD comes from .env

# 3. Create database only if it does not exist yet
$exists = (& $psql -U $user -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname='$db'") 2>$null
if ($exists -eq "1") {
    Write-Host ("Database '" + $db + "' already exists - reusing it (scripts are rerunnable).") -ForegroundColor Yellow
} else {
    Write-Host ("Creating database '" + $db + "'...") -ForegroundColor Cyan
    & $createdb -U $user $db
    if ($LASTEXITCODE -ne 0) {
        Write-Host "Could not create database (check user/password)." -ForegroundColor Red
        Remove-Item Env:\PGPASSWORD -ErrorAction SilentlyContinue
        Read-Host "Press Enter to exit"; exit 1
    }
}

# 4. Run scripts in order
$scripts = @(
  "01_oltp_schema.sql",
  "02_load_oltp.sql",
  "03_olap_schema.sql",
  "04_etl_oltp_to_olap.sql",
  "05_oltp_queries.sql",
  "06_olap_queries.sql"
)
foreach ($s in $scripts) {
    Write-Host ("`n=== Running " + $s + " ===") -ForegroundColor Cyan
    & $psql -U $user -d $db -v ON_ERROR_STOP=1 -f ("scripts/" + $s)
    if ($LASTEXITCODE -ne 0) {
        Write-Host ("FAILED on " + $s) -ForegroundColor Red
        Remove-Item Env:\PGPASSWORD -ErrorAction SilentlyContinue
        Read-Host "Press Enter to exit"; exit 1
    }
}

Remove-Item Env:\PGPASSWORD -ErrorAction SilentlyContinue
Write-Host "`nAll done. Database 'music_store' is ready (schemas: oltp, olap)." -ForegroundColor Green
Write-Host "Open Power BI -> PostgreSQL -> localhost / music_store -> schema olap." -ForegroundColor Green
Read-Host "Press Enter to exit"
