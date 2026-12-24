# Vektur Interstellar — App Review notes

Notes for the App Store submission. Paste the short version into **App Review Information → Notes**.

## Short version (for the Notes field)

> Vektur Interstellar is a free AUv3 audio effect (Audio Unit extension) for iPhone and iPad. It has no standalone
> audio: the app explains how to load the effect and links to support, the website and the privacy policy.
>
> To test: open GarageBand → new Keyboard or Audio Recorder track → track controls → Plug-ins & EQ → Edit → Audio Unit
> Extensions → Dream Music Temple → Vektur Interstellar. Play a few notes; the effect turns them into an evolving
> ambient pad. The full interface, user guide and presets are inside the plug-in (gear icon for Settings).

## Guideline by guideline

| Guideline | How Vektur Interstellar complies |
|---|---|
| **2.5.2** Self-contained | All functionality ships in the binary. Nothing is downloaded or executed. Preset banks (.vibank) are plain JSON lists of parameter values, read as data |
| **2.5.1** Public APIs only | AudioToolbox / AVFoundation (AUv3), Metal / MetalKit, SwiftUI, UniformTypeIdentifiers. No private API |
| **2.5.4** Background modes | None declared. Audio runs inside the host app |
| **2.5.16 / 4.4** Extensions | The AUv3 (`aufx`, subtype `vIst`, manufacturer `Dmtp`) works as described: audio in, processed audio out, full interface in the plug-in view, any window size |
| **4.2** Minimum functionality | A full effect: 24 factory presets, six screens of controls, twelve tempo-synced LFOs, user presets with bank export/import, Metal visuals. The container app gives setup instructions for each major host, as is usual for AUv3-only apps |
| **5.1.1** Data collection | None. No accounts, analytics, ads, tracking or network access. App Privacy: "Data Not Collected" |
| **5.1.1 (iv)** Permission strings | None: the app and effect ask for no permissions (no microphone, camera, photos or location) |
| **Privacy manifest** | `PrivacyInfo.xcprivacy` in the app and in the extension: no tracking, no tracking domains, no collected data. Required-reason APIs: UserDefaults (CA92.1 — visual settings such as frame rate and Calm mode) and system boot time (35F9.1 — elapsed time between frames for the visual animation) |
| **Export compliance** | `ITSAppUsesNonExemptEncryption = NO` (no encryption beyond what iOS provides) |
| **Files & document types** | Files come in only when the user picks them (document picker / Files / AirDrop) and are read once to import presets. One exported type: `com.dreammusictemple.vekturinterstellar.bank` (.vibank, JSON). Export uses the system save sheet or Share |
| **Audio on launch** | The app plays no sound. The effect only processes audio the host sends it |
| **5.2** Intellectual property | DSP, visuals, presets and artwork are original (DMT Cymatics / Dream Music Temple). Other companies' app names (GarageBand, Logic Pro, AUM, Cubasis) appear only to describe compatibility |
| **Devices** | iPhone and iPad (`TARGETED_DEVICE_FAMILY = 1,2`), iOS 17 or later |

## Links and contact

| App Store Connect field | Value |
|---|---|
| Privacy Policy URL | https://dreammusictemple.github.io/privacy.html |
| Support URL | https://dreammusictemple.github.io/vektur-interstellar.html |
| Marketing URL | https://dreammusictemple.github.io/vektur-interstellar.html |
| Support email | DMTcymatics@humanoid.net (also shown in the app and in the plug-in under Settings → About) |
| Price | Free, no in-app purchases |

## Before submitting

- [ ] Build with the iOS 27 SDK or later: GitHub Actions → **TestFlight** (see `docs/TESTFLIGHT.md`).
- [ ] The privacy report (App Store Connect → the build → Privacy report) should list the two manifests.
- [ ] Screenshots of the plug-in inside a host (GarageBand or AUM) at 6.9″ iPhone and 13″ iPad sizes.
- [ ] App Privacy questionnaire: "Data Not Collected".
- [ ] Age rating: 4+ (all answers "None").
- [ ] Test in GarageBand, AUM and Logic Pro for iPad: preset save/recall, bank export and import, project save and
      reopen (same sound, preset name and screen), automation, and 44.1 / 48 / 96 kHz.
