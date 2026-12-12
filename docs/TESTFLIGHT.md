# Getting Vektur Interstellar onto TestFlight (no Mac needed)

GitHub builds, signs and uploads the app for you (`.github/workflows/testflight.yml`, on GitHub's
Xcode 27 image — the same setup as Vektur VJ). You do the one-time setup below in a browser.

## Identifiers

| Item | Value |
|---|---|
| App Store name / SKU | Vektur Interstellar / `VEKTURINTERSTELLAR` |
| App bundle ID | `com.dreammusictemple.vekturinterstellar` |
| AUv3 bundle ID | `com.dreammusictemple.vekturinterstellar.auv3` |
| AUv3 type / subtype / manufacturer | `aufx` / `vIst` / `Dmtp` |
| Preset bank file type | `com.dreammusictemple.vekturinterstellar.bank` (`.vibank`) |
| Price | Free, no in-app purchases |

All of these are permanent after the first upload. No App Group is needed.

## 1. API key and Team ID

Add four repository secrets in **DreamMusicTemple/Vektur-Interstellar → Settings → Secrets and variables → Actions →
New repository secret**. They are named for this app only, so they can't be mixed up with another app's secrets:

| Name | Value |
|---|---|
| `VEKTUR_INTERSTELLAR_ASC_KEY_ID` | Key ID of an App Store Connect API key with the **Admin** role (10 characters) |
| `VEKTUR_INTERSTELLAR_ASC_ISSUER_ID` | Issuer ID (UUID shown above the keys list) |
| `VEKTUR_INTERSTELLAR_ASC_PRIVATE_KEY` | the whole `AuthKey_<KeyID>.p8` text, including the BEGIN/END lines |
| `VEKTUR_INTERSTELLAR_APPLE_TEAM_ID` | your 10-character Team ID (developer.apple.com › Account › Membership details) |

The values can be the same key you use for your other apps, or a new key made just for this one
(App Store Connect › Users and Access › Integrations › App Store Connect API › +, Access: Admin).

## 2. Create the app record

App Store Connect → **Apps → + → New App**
- Platform: **iOS**
- Name: **Vektur Interstellar** (if taken, try "Vektur Interstellar FX")
- Primary language: English (U.K.) or (U.S.)
- Bundle ID: `com.dreammusictemple.vekturinterstellar`
  — if it isn't in the list yet, run the workflow once (step 3): the archive step registers it, then the upload stops
  with "no suitable application record". Create the app now and run the workflow again.
- SKU: `VEKTURINTERSTELLAR` · User access: Full access

Then fill in (can be done any time before App Store review):
- **Pricing and Availability:** Free.
- **App Information:** Category Music; Privacy Policy URL https://dreammusictemple.github.io/privacy.html
- **App Privacy:** Data Not Collected.
- **Version page:** Support URL and Marketing URL https://dreammusictemple.github.io/vektur-interstellar.html

## 3. Run the build

1. Repository → **Actions → TestFlight → Run workflow → Run workflow**.
   The first time, you can tick **Skip the DSP tests** to get to the Xcode step sooner.
2. If a step fails, open the run: compiler errors are listed as annotations at the top. Send me those (or download
   **logs-N** from the Artifacts section and send `archive.log`). I'll fix it and you run it again.
3. A green run ends with "Uploaded Vektur Interstellar 1.0.0 (build N)". It appears in App Store Connect →
   TestFlight about 5–30 minutes later.

## 4. Install it

1. App Store Connect → TestFlight → **Internal Testing → +**, create a group (e.g. "Me") and add yourself.
2. Install **TestFlight** on your iPhone/iPad and accept the invite.
3. Open GarageBand (or AUM / Logic Pro) and load **Audio Unit Extensions › Dream Music Temple › Vektur Interstellar**.

Encryption is declared in the app (`ITSAppUsesNonExemptEncryption = NO`), so TestFlight won't ask the export question.

Each later build: Actions → TestFlight → Run workflow. The build number rises on its own. To release a new version,
change `MARKETING_VERSION` in `tools/gen_xcodeproj.py` and `project.yml`, then run `python3 tools/gen_xcodeproj.py`.
