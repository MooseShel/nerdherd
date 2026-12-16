# Build & release with GitHub Actions (replaces Codemagic)

Two workflows live in `.github/workflows/`:

| Workflow | Trigger | What it does |
|---|---|---|
| `ci.yml` | every push / PR to `master` | `flutter analyze`, `flutter test`, unsigned iOS build (macOS), debug APK |
| `ios-release.yml` | manual (Actions → *iOS Release* → Run) or a `v*` tag | signs, builds an IPA, uploads to App Store Connect / TestFlight |

Signing uses Codemagic's open-source CLI ([codemagic-ci-cd/cli-tools](https://github.com/codemagic-ci-cd/cli-tools)),
which fetches/creates the distribution certificate and provisioning profile through the
App Store Connect API. You don't need a Codemagic account and you don't have to export a .p12 by hand.

## One-time setup

1. **Create a new App Store Connect API key.** Go to App Store Connect → Users and Access → Integrations →
   App Store Connect API, then Generate. Choose the *App Manager* role. Download the `.p8` and note the
   **Key ID** and **Issuer ID**. Never put the `.p8` in the repo.
2. **Create a certificate private key** (only once):
   ```bash
   ssh-keygen -t rsa -b 2048 -m PEM -f ios_distribution_private_key -q -N ""
   ```
   If Codemagic's existing key is still available, reuse it. Otherwise the first run creates
   a new distribution certificate signed with this key.
3. **Add repository secrets** under Settings → Secrets and variables → Actions:

   | Secret | Value |
   |---|---|
   | `APP_STORE_CONNECT_ISSUER_ID` | Issuer ID |
   | `APP_STORE_CONNECT_KEY_IDENTIFIER` | Key ID |
   | `APP_STORE_CONNECT_PRIVATE_KEY` | full contents of the `.p8` file |
   | `CERTIFICATE_PRIVATE_KEY` | full contents of `ios_distribution_private_key` |
   | `ENV_FILE_CONTENT` | production `.env` contents (no TEST_USER_* lines) |

   Optional repository **variable**: `APP_STORE_APP_ID` (the numeric Apple ID of the app). When it is set,
   the build number is set to the latest TestFlight build plus one.
4. Optional: in Settings → Environments → `production`, add yourself as a required reviewer so every
   release waits for approval.

## Local development (Windows)

iOS builds need macOS, so CI does them. Everything else runs locally:

```powershell
copy .env.example .env          # fill in values once
.\scripts\check.ps1             # pub get + analyze + tests (same gates as CI)
.\scripts\check.ps1 -Android    # also builds a debug APK
flutter run --dart-define-from-file=.env   # Android emulator / Chrome / Windows
```

In VS Code, use the **nerd_herd (debug)** launch config, which passes the flag for you.

Config is injected at compile time (`--dart-define-from-file`). `.env` is **no longer bundled**
inside the app as a readable asset.
