# M2: Google Play release checklist

Do this only after the M1 APK has been validated on real phones.

## Costs and account

* Google Play Console registration: **US$25, one time**. Personal accounts
  need identity verification.
* New **personal** developer accounts must run a **closed test with at least
  12 testers who stay opted in for 14 continuous days** before they can apply
  for production access. Organisation accounts are exempt.

## Build

```powershell
powershell -ExecutionPolicy Bypass -File scripts\build-aab.ps1
```

Produces `dist\bvm-<version>-release.aab`, signed with the upload key from
`.secrets\`. Enrol in **Play App Signing** when creating the app: Google holds
the app signing key, our keystore becomes the upload key (resettable through
Play support if lost). Keep `build\symbols\` for each release to de-obfuscate
crash reports. Raise `version:` in `pubspec.yaml` for every upload.

## Store listing requirements

* **Graphics** (made by `scripts\make-store-assets.ps1`, in `docs\store\`):
  app icon `icon-512.png` (512 x 512) and feature graphic
  `feature-graphic-1024x500.png`. You still need **at least 2 phone
  screenshots** (chat list, a chat, settings). Release builds block
  screenshots, so run a debug build on the emulator
  (`flutter run --dart-define-from-file=.env`) with two test accounts and use
  the emulator's camera button. Never show real conversations.
* **Texts** (suggestions):
  * Short description (max 80 characters): `Private 1-to-1 messenger. End-to-end encrypted. History only on your phones.`
  * Full description: what it does (1-to-1 text, photos, view-once photos,
    voice messages, files, location sharing, edits and reactions;
    auto-delete timers, secondary password, screenshots blocked, no contact
    upload, no ads or tracking), and that chat history is never backed up.
* **Category**: Communication. **Contact e-mail**: the one in the privacy
  policy.
* **Privacy policy URL**: a public link to the policy. Simplest: make the
  repository public and use the GitHub link of `PRIVACY_POLICY.md`, or turn
  on GitHub Pages. The text in the app comes from the same file.
* **Account deletion**: the in-app "Delete my account" exists. Play also
  requires a **web link** where users can request deletion without the app.
  The privacy policy's "Your rights" section (deletion by e-mail) at its
  public URL is enough; enter that URL.
* **Target API level**: targetSdk 36 (Flutter 3.47 default) meets the 2026
  requirement.
* **Content rating** questionnaire: messaging app with user-to-user
  communication.
* **Permissions**: INTERNET, POST_NOTIFICATIONS, RECORD_AUDIO (voice
  messages, asked when the user first records), ACCESS_COARSE_LOCATION /
  ACCESS_FINE_LOCATION (asked when the user first shares a location; read
  once in the foreground), plus WorkManager's RECEIVE_BOOT_COMPLETED /
  WAKE_LOCK / FOREGROUND_SERVICE / FOREGROUND_SERVICE_SHORT_SERVICE and
  FCM's own. No background location and no location foreground service (the
  location plugin's tracking service is removed from the manifest), no
  storage permission (system pickers). The foreground-only location use
  needs no background-location declaration, but the Data safety answers
  below must mention location and audio. If the Play Console asks about
  foreground service types, the only one is WorkManager's short service for
  the auto-delete sweep.

## Data safety form (draft answers)

| Question | Answer |
|---|---|
| Does the app collect or share user data? | Collects; does not share. |
| Encrypted in transit? | Yes (TLS; messages also end-to-end encrypted). |
| Can users request deletion? | Yes, in the app and via the web link. |
| Personal info: e-mail address | Collected, required. Purpose: account management (sign-in codes). |
| Personal info: phone number | Collected, required. Purpose: account management. Stored encrypted. |
| Personal info: user ids (username) | Collected, required. Purpose: app functionality (discovery). |
| Photos | Same as messages: end-to-end encrypted, unreadable by the developer, held until delivery (at most 7 days). Metadata is stripped on the phone. |
| Audio: voice messages | Same as photos (end-to-end encrypted, held until delivery, at most 7 days). Only recorded when the user taps the microphone. |
| Files and docs | Same as photos (end-to-end encrypted, at most 5 MB, held until delivery, at most 7 days). |
| Location: precise location | Only when the user shares it in a chat: read once on the phone and sent end-to-end encrypted to that one person, like a message. Not used for anything else, never in the background. |
| Messages: other in-app messages | Collected only as end-to-end-encrypted data that the developer cannot read, held until delivery. Google's guidance: data that is end-to-end encrypted and unreadable by the developer may be declared as not collected; review the current wording before answering. |
| Device or other ids | Firebase Installation ID for push, if push is enabled. Purpose: app functionality. |
| Contacts, app activity, web history, health, financial | Not collected. |
| Note on end-to-end encrypted data | Photos, audio, files and shared locations above are only ever handled as end-to-end-encrypted data that the developer cannot read. Check Google's current wording on whether such data counts as "collected" before answering; if it does, declare them as collected for "App functionality", not shared, encrypted in transit. |
| Analytics / advertising | None. |

## Closed test plan

1. Create the app, upload the AAB to **Testing > Closed testing**.
2. Add at least 12 testers (Google Group or e-mail list), share the opt-in link.
3. Keep them opted in for 14 days; collect feedback; ship fixes as new uploads.
4. Apply for production access with the answers about the test.
