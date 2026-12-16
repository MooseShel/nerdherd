---
description: How to release the app to the App Store using GitHub Actions and App Store Connect
---

# Deploy to App Store

This workflow guides you through triggering a Cloud Build, submitting to TestFlight, and releasing to the App Store.

## 1. Trigger the Build (GitHub Actions)
Releases run on GitHub Actions (`.github/workflows/ios-release.yml`); setup is in `docs/CI_SETUP.md`.

Either:
*   **GitHub website**: repo -> **Actions** -> **iOS Release (TestFlight)** -> **Run workflow** (branch `master`, "Upload" checked), or
*   **Command line**: `gh workflow run ios-release.yml --ref master -f upload=true`, or
*   **Tag**: `git tag v2.2.1 && git push origin v2.2.1`

*   *The workflow signs the app, builds the IPA with the latest stable Xcode, sets the build number to the latest TestFlight build + 1, and uploads to App Store Connect.*
*   *Wait for it to finish (typically 20-40 mins, plus queue time for macOS runners). Watch with `gh run watch`.*
*   *Before releasing a build that depends on new Supabase migrations or edge functions, apply/deploy those first.*

## 2. Verify in App Store Connect
1.  **Login** to [App Store Connect](https://appstoreconnect.apple.com/).
2.  Go to **My Apps** -> **Nerd Herd**.
3.  Click on the **TestFlight** tab at the top.
4.  You should see your new version (e.g., `2.2.0 (61)`) processing or ready.
    *   *If "Missing Compliance", click "Manage" -> Answer "No" to the encryption questions (since you are using standard HTTPS).*

## 3. Submit for Review
1.  Go to the **App Store** tab (main dashboard for the app).
2.  In the left sidebar, under **Production**, verify you are on **1.0 Prepare for Submission** (or click "+" to create a new version if needed).
3.  **Build Section**:
    *   Scroll down to the "Build" section.
    *   Click **Add Build**.
    *   Select the build (e.g. `2.2.0 (61)`) you just verified in TestFlight.
    *   Click **Done**.
4.  **Metadata Check**:
    *   Ensure all screenshots, description, keywords, and support URL are filled out.
    *   Ensure "App Review Information" (Sign-in required) has the **Demo Account** we prepared earlier.
5.  **Submit**:
    *   Click **Add for Review** (top right).
    *   Click **Submit to App Review**.

## 4. Release (After Approval)
*   Review typically takes 24-48 hours.
*   Once approved, the status changes to **Ready for Sale** (if you chose "Automatically release") or **Pending Developer Release**.
*   If pending, go back to App Store Connect and click **Release This Version**.
