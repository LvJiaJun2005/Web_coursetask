$ErrorActionPreference = "Stop"
$Root = (Resolve-Path (Join-Path $PSScriptRoot "../..")).Path
$EnvFile = Join-Path $Root ".env"
if (-not (Test-Path $EnvFile)) { throw "Copy .env.example to .env first." }
Get-Content $EnvFile | ForEach-Object {
 if ($_ -match '^\s*([^#=]+)=(.*)$') {
  [Environment]::SetEnvironmentVariable($matches[1].Trim(),$matches[2].Trim(),"Process")
 }
}
if (-not $env:MIGRATOR_PASSWORD) { throw "MIGRATOR_PASSWORD is required" }
if (-not $env:MIGRATOR_USERNAME) { $env:MIGRATOR_USERNAME="app_migrator" }
if (-not $env:DB_HOST) { $env:DB_HOST="localhost" }
if (-not $env:DB_PORT) { $env:DB_PORT="5432" }
if (-not $env:DB_NAME) { $env:DB_NAME="campus_ops_db" }
$env:MIGRATION_DB_URL="jdbc:postgresql://$($env:DB_HOST):$($env:DB_PORT)/$($env:DB_NAME)?currentSchema=app"
Push-Location $Root
try { mvn -B -pl backend flyway:migrate; if ($LASTEXITCODE -ne 0) { throw "Flyway failed" } }
finally { Pop-Location }