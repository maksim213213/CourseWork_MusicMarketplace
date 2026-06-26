# ============================================================================
# run_script_02.ps1  -  Run scripts/02_load_oltp.sql against the music_store DB
# Right-click -> "Run with PowerShell", or:
#   powershell -ExecutionPolicy Bypass -File run_script_02.ps1
# Runs from the project root so the data/ paths in \copy resolve.
# ============================================================================
$ErrorActionPreference = "Continue"   # psql prints to stderr; we check exit codes
Set-Location -Path $PSScriptRoot

# --- load credentials from .env (KEY=VALUE lines) -------------------------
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

# --- config ---------------------------------------------------------------
$user   = if ($env:PGUSER)     { $env:PGUSER }     else { "postgres" }
$db     = if ($env:PGDATABASE) { $env:PGDATABASE } else { "music_store" }
$script = "scripts/99_oltp_updates.sql"   # $env:PGPASSWORD comes from .env

# --- locate psql.exe ------------------------------------------------------
$psqlItem = Get-ChildItem "C:\Program Files\PostgreSQL\*\bin\psql.exe" -ErrorAction SilentlyContinue |
            Sort-Object FullName -Descending | Select-Object -First 1
if (-not $psqlItem) {
    Write-Host "ERROR: psql.exe not found under C:\Program Files\PostgreSQL\*\bin" -ForegroundColor Red
    Read-Host "Press Enter to exit"; exit 1
}
$psql = $psqlItem.FullName
Write-Host ("Using psql: " + $psql) -ForegroundColor Green

# --- run ------------------------------------------------------------------
Write-Host ("=== Running " + $script + " on '" + $db + "' ===") -ForegroundColor Cyan
& $psql -U $user -d $db -v ON_ERROR_STOP=1 -f $script
$code = $LASTEXITCODE

Remove-Item Env:\PGPASSWORD -ErrorAction SilentlyContinue

if ($code -ne 0) {
    Write-Host ("FAILED (exit " + $code + ")") -ForegroundColor Red
    Read-Host "Press Enter to exit"; exit $code
}
Write-Host "`nDone. OLTP data loaded." -ForegroundColor Green
Read-Host "Press Enter to exit"
