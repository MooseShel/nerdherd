# Local pre-push check: the same gates CI runs (minus the macOS-only iOS build).
# Usage:  .\scripts\check.ps1            (analyze + tests)
#         .\scripts\check.ps1 -Backend   (also live backend security checks;
#                                         needs TEST_USER_* in .env)
#         .\scripts\check.ps1 -Android   (also builds a debug APK)
param([switch]$Android, [switch]$Backend)
$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)

if (-not (Test-Path .env)) { Write-Warning '.env missing - copying .env.example'; Copy-Item .env.example .env }

flutter pub get;                                          if ($LASTEXITCODE) { exit $LASTEXITCODE }
flutter analyze;                                          if ($LASTEXITCODE) { exit $LASTEXITCODE }
flutter test;                                             if ($LASTEXITCODE) { exit $LASTEXITCODE }
if ($Backend) {
  # Read-only / must-be-refused checks against the real backend.
  $env:RUN_BACKEND_TESTS = '1'
  try { flutter test test/backend } finally { Remove-Item Env:RUN_BACKEND_TESTS }
  if ($LASTEXITCODE) { exit $LASTEXITCODE }
}
if ($Android) {
  flutter build apk --debug --dart-define-from-file=.env; if ($LASTEXITCODE) { exit $LASTEXITCODE }
}
Write-Host "All checks passed." -ForegroundColor Green
