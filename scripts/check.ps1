# Local pre-push check: the same gates CI runs (minus the macOS-only iOS build).
# Usage:  .\scripts\check.ps1            (analyze + tests)
#         .\scripts\check.ps1 -Android   (also builds a debug APK)
param([switch]$Android)
$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)

if (-not (Test-Path .env)) { Write-Warning '.env missing - copying .env.example'; Copy-Item .env.example .env }

flutter pub get;                                          if ($LASTEXITCODE) { exit $LASTEXITCODE }
flutter analyze --no-fatal-infos --no-fatal-warnings;     if ($LASTEXITCODE) { exit $LASTEXITCODE }
flutter test;                                             if ($LASTEXITCODE) { exit $LASTEXITCODE }
if ($Android) {
  flutter build apk --debug --dart-define-from-file=.env; if ($LASTEXITCODE) { exit $LASTEXITCODE }
}
Write-Host "All checks passed." -ForegroundColor Green
