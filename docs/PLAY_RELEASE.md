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

**Upload only what `build-aab.ps1` builds.** It sets `DISTRIBUTION=play`,
which removes the donation card (see "Payments" below). The APK from
`build-apk.ps1` is for the website only.

## Sign-in for reviewers (App content > App access)

Google's reviewers use only what you enter under App access. They do not sign
up with their own e-mail and cannot read codes sent to your inbox, and Google
asks for reusable credentials that [get past one-time codes](https://support.google.com/googleplay/android-developer/answer/15748846?hl=en).
BVM therefore has one **review account** that signs in with a password. Every
other account keeps using e-mail codes: the app offers the password step only
for the address in `REVIEW_EMAIL`, and the server accepts passwords only for
accounts that have one (normal accounts never get one).

Set it up once, on your laptop and emulator:

1. **Pick the address**: one you can read, for example
   `bvm.apps.official+review@gmail.com` (Gmail delivers `+review` mail to the
   normal inbox, so you can still receive codes for it if ever needed).
2. **`.env`**: `REVIEW_EMAIL=bvm.apps.official+review@gmail.com`, then rebuild
   (APK for the emulator, later the AAB).
3. **Supabase > Authentication > Users > Add user > Create new user**: that
   address, a random password of at least 24 characters from your password
   manager (the "review password"), and tick **Auto Confirm User**.
4. **Within 24 hours** (accounts that never finish registering are deleted
   after 24 hours), register it in the app on the emulator: enter the
   address, tick the terms box, Continue, enter the review password. Then:
   * username, for example `bvm_review`; a phone number you control (stored
     encrypted, never shown);
   * a main **app password** for the reviewers, for example 4 random words.
     Leave the secondary password empty, or set one and mention it in the
     instructions if you want reviewers to see that feature.
5. **Give it a contact**: from your own account, start a chat with
   `bvm_review` and send a message; reply from the emulator and accept. Wait
   for one sync (about 30 seconds), then **Settings > Sign out** on the
   emulator. This saves the encrypted backup with the contact, so a reviewer
   sees your account in the chat list (the chats themselves start empty:
   history is never backed up).
6. **Play Console > App content > App access** > "All or some functionality
   is restricted" > Add instructions:
   * Username: the review address. Password: the review password.
   * Any other instructions (fill in the two placeholders):

     > 1. Tap Get started. 2. Enter the e-mail above, tick the box, tap
     > Continue. This review account signs in with the password above
     > instead of an e-mail code. 3. When the app asks for the BVM password,
     > enter: `<APP PASSWORD>`. BVM asks for it every time it opens. 4. The
     > chat list contains our account `@<YOUR USERNAME>`; messages to it are
     > answered within 24 hours. "Saved Messages (You)" at the top works
     > without a second person (text, photos, voice messages, files,
     > location). 5. Screenshots and screen recording are blocked by design.
     > 6. If the app says the account is active on another phone, tap "Use
     > BVM on this phone" and enter the review password.

Keep the account working for as long as the app is on Play: don't change its
passwords or delete it, and update App access if you do. Only its contact
(your account) can be reached from it, so a leaked review password exposes
nothing but an empty test chat; still, use a long random one, because the
address is built into the app.

## Payments and donations

* The Play build has **no donation card and no payment link**. Google's
  [payments policy](https://support.google.com/googleplay/android-developer/answer/9858738?hl=en-GB)
  exempts only tax-exempt donations from Play billing, and apps have been
  removed over donation buttons. The website APK keeps the card.
* Don't mention donations in the store listing or link to a donation page
  from it.
* A future paid plan (more chats for the secondary password, Saved Messages)
  must use **Google Play Billing** in the Play build. The app already says
  such a plan "will come"; that is allowed, selling it outside Play is not.

## User content, terms and reporting

BVM is private 1-to-1 chat, which Google's
[user-generated content rules](https://support.google.com/googleplay/android-developer/answer/12923286)
do not clearly cover. It meets them anyway:

* **Terms of use** (`TERMS.md`): accepted with a checkbox (with the 13+ age
  confirmation) before the first sign-in code is sent; readable in Settings
  > Terms of use and on the website (`terms.html`). They ban child sexual
  abuse material (zero tolerance), harassment, threats, spam and illegal
  content, and explain reporting.
* **Report and Block** in every chat (Chat info) and on every message
  request. Reports restrict an account after several reports; you review
  restricted accounts (`private.restricted_accounts`) and suspend with
  `private.suspend_user` (README, operator section).
* **Serious reports by e-mail** (bvm.apps.official@gmail.com): answer them,
  suspend the account if it broke the terms, and report child sexual abuse
  material to the authorities where the law requires it.
* The stricter [Child Safety Standards](https://support.google.com/googleplay/android-developer/answer/14747720)
  apply to the Social and Dating categories and random-chat apps. Choose the
  **Communication** category and they don't apply.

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
    Describe the secondary password plainly ("a second password that opens
    BVM and erases the chat you chose, on both phones"); no claims like
    "unhackable".
* **Category**: Communication. **Contact e-mail**: the one in the privacy
  policy.
* **Privacy policy URL**: `https://<owner>.github.io/<repo>/privacy.html`
  from the website (`scripts\publish-website.ps1`). The text in the app
  comes from the same file.
* **Account deletion**: the in-app "Delete my account" exists. Play also
  requires a **web link** where users can request deletion without the app:
  use the same privacy policy URL (its "Your rights" section explains
  deletion by e-mail).
* **Target API level**: targetSdk 36 (Flutter 3.47 default) meets the 2026
  requirement. All 64-bit native libraries are 16 KB page aligned (checked
  with `llvm-readelf` on the 1.0.0 APK).
* **Content rating** questionnaire: messaging app; users can interact and
  exchange photos and files; **users can share their location with other
  users** (only when they choose to, once); no purchases.
* **Permissions**: INTERNET, POST_NOTIFICATIONS, RECORD_AUDIO (voice
  messages, asked when the user first records), ACCESS_COARSE_LOCATION /
  ACCESS_FINE_LOCATION (asked when the user first shares a location; read
  once in the foreground), plus WorkManager's RECEIVE_BOOT_COMPLETED /
  WAKE_LOCK / ACCESS_NETWORK_STATE and FCM's own. **No foreground services**
  (WorkManager's and the location plugin's are removed from the manifest),
  so there is no foreground-service declaration. No background location, no
  storage permission (system pickers).

## Data safety form (draft answers)

Google's form guidance says data sent off the phone but
[unreadable by anyone except sender and recipient because of end-to-end encryption](https://support.google.com/googleplay/android-developer/answer/10787469?hl=en)
does not need to be declared. That covers every message, photo, voice
message, file, shared location, edit, reaction and typing signal in BVM. The
hosting provider and the push service process data on BVM's behalf, which
Google counts as a service provider, not "sharing".

| Question / data type | Answer |
|---|---|
| Does the app collect or share user data? | Collects; does not share. |
| Is all collected data encrypted in transit? | Yes. |
| Can users request that data is deleted? | Yes (in the app, and by e-mail via the privacy policy). |
| Personal info > Email address | Collected, required. Purpose: Account management. |
| Personal info > Phone number | Collected, required. Purpose: Account management. (Stored encrypted.) |
| Personal info > User IDs | Collected, required. Purposes: App functionality, Account management. (Account id and username.) |
| Device or other IDs | Collected, required, if the build has push (`FIREBASE_*` in `.env`). Purpose: App functionality. (Firebase Installation ID for the content-free wake-up.) |
| Personal info > Name | Collected, optional. Purpose: Account management. (The display name inside the encrypted account backup; see the note below.) |
| Photos and videos > Photos | Collected, optional. Purpose: Account management. (The profile picture inside the encrypted account backup; see the note below.) |
| Messages, Photos sent in chats, Audio, Files and docs, Location | **Not collected**: end-to-end encrypted, only the two phones hold the keys. |
| Contacts (address book), App activity, Web browsing, App info and performance, Financial, Health | Not collected. No analytics, no crash reporting SDK, no ads. |

Note on the account backup: it holds the display name, profile picture,
contact list and password verifiers, encrypted on the phone with a key from
the app password, so the developer cannot read it. It is not a message
between two people, so the end-to-end exemption's wording does not clearly
cover it. Declaring it as above is the safe choice: declaring data you only
hold encrypted is never a violation; leaving out data the form asks for can
be.

## Closed test plan

1. Create the app, upload the AAB to **Testing > Closed testing**.
2. Add at least 12 testers (Google Group or e-mail list), share the opt-in link.
3. Keep them opted in for 14 days; collect feedback; ship fixes as new uploads.
4. Apply for production access with the answers about the test.
