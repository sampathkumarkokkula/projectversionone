# BVM

Privacy-first 1-to-1 messenger for text, photos, voice messages, files and
shared locations. Android first, Flutter codebase reusable for iOS.

Status: **milestone M1 (release APK), feature update v2**. See
[SECURITY.md](SECURITY.md) for the security model and its limits, and
[PRIVACY_POLICY.md](PRIVACY_POLICY.md) for the policy draft.

## Features

### Messaging
| Feature | How it works |
|---|---|
| 1-to-1 text chat | End-to-end encrypted with Olm (Double Ratchet) via the audited vodozemac library. Up to 4000 characters per message. |
| Photos (images only) | Gallery or camera. Before encryption the photo is rotated upright, **stripped of all metadata** (GPS location, camera, time) and shrunk to at most 1600 px / about 300 KB. It travels in encrypted parts of 30 KB through the same relay as messages and is deleted from the server on delivery, at the latest after **7 days** (text: 30 days). No storage bucket, no "save to gallery". |
| Reply to a message | **Swipe the message to the right** (yours or theirs), or long-press > Reply. Only the id of the original travels, never a copy of its text, so a reply cannot keep an expired message alive. If the original is gone the quote says "Message no longer available". |
| Delete a message | Long-press > Delete for me (this phone), or Delete for everyone (your own messages; an encrypted delete command removes it from the other phone too). |
| Copy text | Long-press > Copy text. |
| Voice messages | Microphone button (shown while the text field is empty): tap to record, then Send or the bin. Mono AAC at 32 kbit/s (about 240 KB a minute), at most 5 minutes. The recorder's temporary file is read and deleted at once; playback streams from memory, no decrypted copy on disk. Sent in encrypted parts like photos. Recording and playback stop when BVM goes to the background. |
| Files (PDF, documents, ...) | Paperclip > File, up to 5 MB, through the system file picker (no storage permission). Sent as is, in encrypted parts like photos; the name is cleaned (no folders, no control or direction characters). Tap a file to **Open** it in another app (a temporary decrypted copy in BVM's private cache, read-only for that app, deleted when BVM starts or locks) or **Save to phone** (outside BVM's protection). The app that opens it is chosen from the file extension, never from what the sender claims. |
| View-once photos | Paperclip > View-once photo. Not kept on the sender's phone. The recipient taps to open it once; it is deleted in the same step and the sender sees "Opened". Unopened ones are deleted after 14 days. Cannot be forwarded. |
| Share location | Paperclip > Location: the current position, read once in the foreground and confirmed before sending. Only the coordinates travel (encrypted); no map is loaded in BVM. "Open in maps" hands them to a maps app (or OpenStreetMap in the browser if there is none). |
| Edit a message | Long-press > Edit, for your own text messages up to **15 minutes** after sending (notes in Saved Messages at any time). An encrypted edit command updates the other phone; both show "edited". The other phone accepts edits only from the author and only within the window. |
| Reactions | Long-press > one of the quick emojis, or + for more. One reaction per person and message; tap the same emoji again (or your reaction under the bubble) to remove it. Encrypted, travel as receipts. |
| Forward | Long-press > Forward, to any accepted chat or Saved Messages. A new copy is sent; there is no "forwarded from" label. |
| Typing indicator | "typing…" under the name (and in the chat list) while the other person writes. At most one encrypted signal every 5 seconds, only for accepted chats, never stored, expires on the server within a minute. Settings > Privacy > Typing indicator turns it off both ways. |
| Invite a friend | Chat list (person icon) or Settings: opens the share sheet with your username and the download link (`INVITE_URL` in `.env`, else the website from `WEBSITE_REPO`). No contacts are read. |
| Saved Messages (You) | A personal notes chat pinned at the top of the chat list (its id is your own user id). Text and photos saved there stay in this phone's encrypted database and are **never sent anywhere**, not even to the server; no timer, no receipts. It is not backed up (like all chat history) and, in the free version, cannot be selected for the secondary password (planned for a paid plan). |
| Message search | Search icon in the chat list (all chats) or in a chat (that chat only). Runs only on the phone, over text messages and file names; tap a result to jump to the message. |
| Delivery and read receipts | ✓ sent, ✓✓ delivered, blue ✓✓ read. Not sent for message requests. |
| Offline queue | Messages written offline are encrypted at once and sent when the connection is back. |
| Bounded server storage | Undelivered data per recipient is capped at 25 MB (12 MB from any one sender; v8 raised these from 10 / 3 MB so one 5 MB file, about 9 MB once encrypted, fits). When someone's inbox is full because they haven't opened BVM, new messages wait encrypted in the **sender's** outbox (shown with the clock icon) and go out automatically once there is room. Receipts expire after 3 days, photos after 7, text after 30; everything waiting for a phone that hasn't connected for 30 days is deleted. |

### Profile
| Feature | How it works |
|---|---|
| Username | Unique, 3-24 characters `a-z 0-9 _`. The only way people find you (exact match, no browsing). **Can be changed** in Settings, once every 24 hours; contacts see "old is now new". Reserved names (admin, support, bvm, ...) are refused. |
| Display name | Optional, up to 40 characters, set at registration or in Settings > Name. Chats show it instead of the username; the username is always shown next to it (`@name`) so nobody can pose as someone else. Sent end-to-end encrypted to your chats only; the server never stores it. |
| Profile picture | Tap someone's picture (chat list, chat header, chat info) to see it full screen with pinch-zoom; no save or share. Your own: Settings > tap the picture > View, Change or Remove. Cropped square, 256 px, about 24 KB, no metadata. Sent end-to-end encrypted **only to people you chat with** (not to message requests or blocked users); the server never stores it. |
| Phone number and e-mail | Collected at registration, never shown to anyone. Phone is stored encrypted; e-mail is used for one-time sign-in codes. |

### Auto-delete timers
| Feature | How it works |
|---|---|
| Options | **Off, 1 day, 1 week** (the earlier 1-hour and 5-hour options were removed; chats that already had one keep it until changed). |
| Rules | Applies to messages and photos sent after it is turned on; the countdown starts when a message is sent. Either person can change it and both see a notice. Free version: at most 2 chats with a timer. |
| Enforcement | Expired messages disappear at once on screen, are deleted every 5 s while the app runs and every 15 min when it is closed, and the deletion is relayed to the other phone. |

### Safety
| Feature | How it works |
|---|---|
| Message requests | A chat started by someone new arrives as a **request** (Accept / Block / Report). Until you accept or reply, they get no delivery or read receipts and not your profile picture. |
| Block a user | Chat info or the request banner. The server drops everything they send you from then on (they are not told), and queued envelopes from them are deleted. Settings > Blocked users lists and unblocks them, also after moving to a new phone. |
| Report | Chat info > Report, or Report on a message request: for spam, harassment or anything else against the terms of use. Blocks the user and deletes the chat. Reports contain no messages (end-to-end encryption stays intact). An account reported by **5 different people** (with accounts at least a few days old) is **restricted**: it cannot be found or start new chats. Suspension (and the e-mail ban) is the operator's decision (`private.suspend_user`). The dialog points serious cases (child safety, threats) to the contact e-mail. |
| Terms of use | `TERMS.md`: accepted with a checkbox, together with the 13+ age confirmation, before the first sign-in code is sent; shown in Settings > Terms of use and on the website (`terms.html`). |
| Blocked e-mails and domains | Common throw-away e-mail domains (mailinator, 10minutemail, yopmail, ...) cannot register. The operator can ban more addresses or domains from the SQL editor (see section 2). With the optional Auth hook, banned addresses do not even receive a sign-in code. |
| Delete a chat | Chat info > Delete chat removes it from this phone only. |
| Delete my account | Settings > Delete my account: directory entry, keys, push and inbox tokens, encrypted phone number, e-mail, blocks, reports and waiting envelopes are removed from the server, and everything on the phone is erased. |

### Notifications
| Feature | How it works |
|---|---|
| New-message alerts | **On by default, no setup needed.** They only say "BVM - New message": never who wrote or what, and they are hidden on a secure lock screen. Android 13+ asks for permission after the first unlock (Android Settings > Apps > BVM > Notifications to change it later). |
| App open in the background | Alert as soon as the message arrives (Realtime). |
| App closed | A background task asks the server every ~15 minutes, with a random per-phone token and no login session, whether messages wait. Android may delay it in battery saving. |
| Instant alerts when closed (optional) | Configure Firebase Cloud Messaging (section 3, about 10 minutes, free); the push carries no content. |

### Privacy and the app lock
| Feature | How it works |
|---|---|
| Chat history only on the two phones | SQLCipher-encrypted database, key in the Android Keystore. The server is a thin relay + directory + key store and deletes each envelope as soon as it is delivered. |
| App lock | Password on every start; 60 s grace period when switching apps; no biometrics. |
| Secondary password | Unlocks exactly like the main one, but first silently deletes the chat **you selected** (Settings > Chats erased by secondary password; the free version allows one chat, more will come with a paid plan), on this phone and (by an encrypted command) on the other person's phone. Other chats are untouched. Settings never reveal whether one is set, and inside such a session the selection screen shows a decoy. "Forgot password" deletes the selected chats before the reset. |
| Sign out | Settings > Sign out: saves the encrypted backup, then erases BVM from this phone so you can sign in with another account. The account stays; signing in again restores passwords and contacts (chats empty). |
| Device hardening | Screenshots and screen recording blocked, blank app-switcher preview, no cloud backup or device transfer, incognito keyboard, no online status or last seen, no contact upload. |
| Safety number | Chat info shows a 60-digit number to compare in person; key changes are announced in the chat. |
| One phone per account | Signing in on a new phone moves the account; the old phone stops sending and receiving and can take it back with an e-mail code. |
| Support BVM | Settings > Support BVM, **website APK only** (`build-apk.ps1` sets `DISTRIBUTION=website`): an invitation to donate that opens `DONATION_URL` from `.env` in the browser ("Donations open soon" while it is empty). Donating unlocks nothing. The Play build (`build-aab.ps1`, `DISTRIBUTION=play`) has no donation card, because Google Play allows in-app donation links only for tax-exempt charities. |
| Review account | `REVIEW_EMAIL` in `.env`: that one address signs in with a password set in the Supabase dashboard instead of an e-mail code, for Google Play's reviewers (docs/PLAY_RELEASE.md, "Sign-in for reviewers"). |
| Encrypted account backup | Signing in again (new phone, reinstall) asks for your **existing** app password instead of a new one. It restores both passwords, your name, picture, contact list, timers and blocks; **chat history is never backed up**, so chats come back empty. The phone encrypts the backup with a key derived from your password (Argon2id + AES-256-GCM); the server stores two same-size copies and cannot tell whether a secondary password exists. Restoring with the secondary password behaves like a duress unlock. "Start fresh" skips the backup if you forgot the password. |

## Costs

| Item | Cost |
|---|---|
| Supabase free tier (Postgres, Auth, Realtime, Edge Functions, Vault, pg_cron) | $0, no card. Free projects pause after 7 days without activity; un-pause in the dashboard. |
| E-mail for one-time codes | $0 with a free SMTP account (see below). Supabase's built-in mailer only sends to your own team's addresses, 2 per hour. |
| Firebase Cloud Messaging (optional push) | $0, no card (Spark plan) |
| Google Play developer account (M2) | **US$25 one-time** registration fee |
| Apple Developer Program (M3, iOS) | **US$99 per year**, plus a Mac with Xcode |
| Phone verification via WhatsApp OTP (later) | **Paid per message** in most countries (WhatsApp Business "authentication" category). Not enabled. |

## Repository layout

```
lib/
  core/            env (dart-define config), clock, ids, debug-only logging
  domain/          use cases + ports: lock_service (two passwords), wipe_service,
                   expiry_sweeper, message_service (text, photos, replies,
                   requests, blocks, profile sharing), session_establisher,
                   sync_engine, outbound, timer_policy, payload formats,
                   safety numbers
  data/
    local/         Drift database (SQLCipher, schema v2), key store (Keystore-backed)
    crypto/        OlmCrypto (vodozemac), Argon2idHasher (hashlib)
    media/         ImageProcessor (rotate, strip metadata, shrink; package:image)
    remote/        SupabaseBackend (auth, directory, keys, relay, realtime,
                   blocks, spam reports, username changes)
    push/          local notifications + optional FCM wake-up
    background/    WorkManager task: auto-delete sweep + new-message check
  app/             composition root: bootstrap, services, runtime, account flows,
                   chat actions (block, report, delete chat), account deletion
  presentation/    Riverpod providers; lock, onboarding, chat list, chat, photo
                   viewer, search, chat info, settings, blocked users screens
supabase/
  migrations/      v1 schema + v2 features (RLS policies, RPCs, TTL job, auth hook)
  functions/       push (FCM HTTP v1, FID target), delete-account
  tests/           local PostgreSQL validation (rls_test, rls_v2_test), Deno tests
scripts/           setup-toolchain, env, create-keystore, build-apk, build-aab, test
test/              verifier branch, timer sweep, wipe/relay command, SQLCipher at
                   rest, real vodozemac handshake
```

The domain services persist through the Drift database directly (inside
transactions) instead of separate repository interfaces, so a ratchet step,
the message it encrypted and the outbox entry are always committed together.
Crypto, relay and directory are behind interfaces (`domain/ports.dart`) and
are replaced by fakes in the tests.

**State management: Riverpod**, because it gives compile-time-safe dependency
injection plus reactive state without `BuildContext`, and any provider can be
overridden in tests.

## Versions (verified 31 Oct 2026)

Flutter 3.47.9 (Dart 3.13.7), AGP 9.1, Gradle 9.3.1, JDK 17, Android SDK 36,
NDK 28.2.13676358, Rust 1.99.1. Packages: drift 2.35.3, sqlite3 3.8.0
(SQLCipher via build hooks; `sqlcipher_flutter_libs` is end-of-life),
flutter_secure_storage 11.2.0, supabase_flutter 2.18.3, vodozemac core
0.10.0 (own bindings in native/bvm_olm), hashlib 2.4.2, flutter_riverpod 3.4.3,
firebase_core 5.1.0, firebase_messaging 17.0.1, flutter_local_notifications
22.3.3, workmanager 0.10.10, image_picker 1.2.4, image 4.13.0, http 1.6.0
(added 14 Nov 2026). minSdk 26, targetSdk 36.

## 1. Toolchain (Windows, no admin rights)

```powershell
cd C:\dev\BVM
powershell -ExecutionPolicy Bypass -File scripts\setup-toolchain.ps1
```

Installs into `C:\dev\BVM\.toolchain` (git-ignored, about 8 GB): Temurin JDK 17,
Flutter 3.47.9 (SHA-256 checked), Android command-line tools, platform 36,
build-tools 36.0.0, NDK 28.2, and Rust (rustup, GNU host toolchain + Android
targets; needed to compile vodozemac). Nothing is added to the system PATH;
rustup registers itself under "Installed apps" for the current user. Every
script dot-sources `scripts\env.ps1`, which points JAVA_HOME, ANDROID_HOME,
PUB_CACHE, GRADLE_USER_HOME, RUSTUP_HOME and CARGO_HOME at that folder. Run
`. .\scripts\env.ps1` to use `flutter` in your own shell. Deleting
`.toolchain` removes all of it.

Keep the project outside OneDrive (sync corrupts Gradle/Cargo outputs).

## 2. Supabase (free tier)

1. Create a project at supabase.com (no card needed).
2. **Schema:** in the SQL Editor (New query) paste the whole of
   **`supabase/bvm_all_in_one.sql`** and press Run. That one file contains the
   seven migrations below, in order; it is safe to run again, so it also
   upgrades an existing project. (After changing a migration, regenerate it
   with `scripts\combine-migrations.ps1`.) Or run the seven files one by one,
   in this order (each: paste > Run):
   1. `supabase/migrations/20261031000000_bvm_init.sql`: tables with RLS, RPCs,
      Realtime publication, 5-minute TTL job, phone-encryption key in Vault.
   2. `supabase/migrations/20261115000000_bvm_v2_features.sql`: username
      changes, blocking, spam reports and suspension, e-mail blocklist, the
      notification inbox check.
   3. `supabase/migrations/20261116000000_bvm_v3_account_backup.sql`: the
      encrypted account backup (passwords and contacts survive a new sign-in).
   4. `supabase/migrations/20261118000000_bvm_v4_rate_limits.sql`: per-account
      rate limits on lookups, key claims, sending, reports and backups.
   5. `supabase/migrations/20261119000000_bvm_v5_inbox_quota.sql`: inbox quota
      and shorter lifetimes, so undelivered messages cannot fill the database.
   6. `supabase/migrations/20261122000000_bvm_v6_signup_limits.sql`: sign-up
      caps (per hour, per day, total accounts), removal of unfinished
      sign-ups after 24 hours, limits on the remaining lookups.
   7. `supabase/migrations/20261201000000_bvm_v7_security.sql`: security
      hardening after the audit: storage caps for every envelope type, byte
      budgets, a global cap on waiting data, sliding-window rate limits,
      spam reports restrict instead of suspend, sign-up caps that count only
      confirmed users, Realtime inserts only (see SECURITY.md).

   A project that already ran the earlier files only needs the newer ones. All
   are safe to run again. With the CLI instead: `npx supabase link --project-ref <ref>`
   then `npx supabase db push`.

   **Optional, recommended:** Authentication > Hooks > *Before User Created* >
   Postgres function `public.bvm_before_user_created`. Banned addresses and
   domains then get no sign-in code at all (otherwise they are refused only at
   registration).

   Operator commands (SQL Editor):
   ```sql
   select private.block_email('someone@example.com');  -- ban one address
   select private.block_email_domain('spam.example');  -- ban a domain
   select * from private.restricted_accounts;             -- accounts restricted by spam reports
   select private.suspend_user('name');                    -- suspend and ban the e-mail
   select private.unsuspend_user('name');                  -- lift it, clear reports and the ban

   -- Phone number of one user (stored encrypted; decrypt only for abuse
   -- reports or legal requests, and look up one person, not everyone):
   select u.username, au.email,
          extensions.pgp_sym_decrypt(c.phone_enc, private.contact_key()) as phone
     from private.user_contact c
     join auth.users au on au.id = c.user_id
     left join public.users u on u.id = c.user_id
    where u.username = 'name';
   ```
3. **E-mail one-time codes:**
   * Authentication > Sign In / Providers > Email: enabled (default).
   * Authentication > Emails > SMTP Settings: configure a free SMTP sender
     (for example a Gmail account with an app password: `smtp.gmail.com`,
     port 587; or Brevo's free plan). Without custom SMTP, Supabase only
     delivers to your organisation's team members (fine for a first test).
   * Authentication > Emails > Templates: in **Magic Link** and **Confirm
     signup**, include the code, for example `<p>Your BVM code: {{ .Token }}</p>`,
     and remove the link if you like. New free projects can edit templates only
     after custom SMTP is configured. The app accepts 6-10 digit codes.
4. **Edge Functions** (`push`, `delete-account`, both needed for "Delete my
   account" and instant notifications):
   `powershell -ExecutionPolicy Bypass -File scripts\deploy-functions.ps1`
   (downloads the Supabase CLI, asks for a personal access token, deploys
   both with `--no-verify-jwt`; they verify the caller's token themselves).
5. **Push (optional):** see section 3. Without the `FCM_SERVICE_ACCOUNT`
   secret the push function answers `push-not-configured` and everything
   else works.
6. Project Settings > API Keys: copy the project URL and the **publishable**
   key into `.env` (copy `.env.example`). Never put the secret key in the app.

## 3. Firebase: instant notifications (optional, free)

Without Firebase, notifications still work (section "Notifications"), but a
closed app can take up to ~15 minutes. With Firebase the phone is woken within
seconds. The push contains only `{"t":"wake"}`: Google never sees who wrote,
what, or any ciphertext.

1. **Create the project:** [console.firebase.google.com](https://console.firebase.google.com)
   > *Create a project* (any name). Google Analytics is not needed: turn it
   off. The free Spark plan needs no card.
2. **Add the Android app:** Project overview > *Add app* > Android. Package
   name **`app.bvm.messenger`** (exactly). Skip the SHA-1 and the SDK steps.
   Download **`google-services.json`**.
3. **Put the app settings into `.env`:**
   ```powershell
   powershell -ExecutionPolicy Bypass -File scripts\firebase-env.ps1 C:\Users\<you>\Downloads\google-services.json
   ```
   This fills `FIREBASE_APP_ID`, `FIREBASE_API_KEY`,
   `FIREBASE_MESSAGING_SENDER_ID` and `FIREBASE_PROJECT_ID`. Gradle turns them
   into the Android resources Firebase reads, so the JSON file is not needed in
   the project (keep it out of git).
4. **Create the server key:** Project settings (gear) > *Service accounts* >
   *Generate new private key*. This JSON lets the server send pushes. Treat it
   like a password: never commit it, never put it in the app.
   *Cloud Messaging API (V1)* must be enabled (Project settings > Cloud
   Messaging); it is on by default for new projects.
5. **Deploy the functions and store the key on Supabase:** create a personal
   access token at supabase.com > Account > Access Tokens, then:
   ```powershell
   powershell -ExecutionPolicy Bypass -File scripts\deploy-functions.ps1 -ServiceAccount C:\Users\<you>\Downloads\<project>-firebase-adminsdk-xxxx.json
   ```
   The script downloads the Supabase CLI into `.toolchain` (no Docker or
   Node.js needed), asks for the token (not saved), deploys `push` and
   `delete-account`, and saves the key as the secret `FCM_SERVICE_ACCOUNT`.
   You can delete both downloaded JSON files afterwards; keep the service
   account only if you may redeploy (you can always generate a new one).
6. **Rebuild and install** (`scripts\build-apk.ps1 -SkipTests`). On first
   unlock, allow notifications.

**Check:** send a message from another account while BVM is closed; "BVM -
New message" should appear within seconds. If it doesn't: Supabase dashboard >
Edge Functions > `push` > Logs. `push-not-configured` means the secret is
missing; an `oauth token request failed` error means the service-account key
is wrong or the FCM API is disabled.

Without the `FIREBASE_*` lines in `.env` the app builds without push and
nothing tries to contact Firebase.

## 4. Build the release APK (M1)

```powershell
powershell -ExecutionPolicy Bypass -File scripts\build-apk.ps1
```

The script creates the upload keystore on first use
(`scripts\create-keystore.ps1`: RSA 4096 in `.secrets\upload-keystore.jks`, a
random password in `android\key.properties`, both git-ignored), regenerates the
Drift code, runs the tests, builds an obfuscated, R8-shrunk release APK with
`--dart-define-from-file=.env`, and writes `dist\bvm-<version>-release.apk`
(for example `bvm-1.0.0-1-release.apk`; the version comes from `pubspec.yaml`) plus
a `.sha256` file. **Back up `.secrets\` and `android\key.properties` offline**;
updates must be signed with the same key. Use `-SplitPerAbi` for smaller
per-architecture APKs, `-SkipTests` to skip the tests.

Without `.env`, the APK builds but opens a "not configured" screen.

## 5. Install

* **adb:** enable Developer options > USB debugging on the phone, connect it, then
  `.\.toolchain\android-sdk\platform-tools\adb.exe install -r dist\bvm-1.0.0-1-release.apk`
* **Direct transfer:** copy the APK to the phone (USB, cable, local share), open
  it in Files and allow "Install unknown apps" for that app when Android asks.
  Compare the SHA-256 from the `.sha256` file if the transfer path is not trusted.

Android 8.0 (API 26) or newer.

## 6. Tests

```powershell
powershell -ExecutionPolicy Bypass -File scripts\test.ps1 [-WithOlm] [-WithServer]
```

Runs `flutter analyze` and the Dart unit tests:

* `test/lock_service_test.dart`: the password-verifier branch (main vs
  secondary vs wrong, both verifiers computed on every attempt, decoy slot,
  throttling, settings behaviour in both modes).
* `test/expiry_sweeper_test.dart`: the timer-expiry sweep (timer applies only
  to later messages, expiry boundaries, relayed deletes, received timed
  messages, the 2-chat limit).
* `test/wipe_relay_test.dart`: the wipe/relay command between two simulated
  phones (offline queue, relay, execution on the peer, late messages dropped,
  local-only reset wipe, peer timer changes, receipts).
* `test/encrypted_database_test.dart`: SQLCipher encryption at rest.
* `test/olm_crypto_test.dart`: the real vodozemac handshake and ratchet,
  replay rejection, forged one-time-key signatures, fallback keys, pickle
  encryption. `-WithOlm` compiles vodozemac for the PC (needs the Rust
  toolchain) so these run; otherwise they are skipped.

`-WithServer` also runs both Supabase migrations twice plus
`supabase/tests/rls_test.sql` (registration, directory privacy, key claims,
relay RLS, TTL clamp, push coalescing, phone encryption, deletion cascades) and
`supabase/tests/rls_v2_test.sql` (blocked domains and the auth hook, username
changes and the 24-hour limit, silent block dropping, inbox token, spam
suspension) on a throw-away local PostgreSQL 17 with Supabase stubs,
type-checks the Edge Functions and runs `supabase/tests/fcm_test.ts` with Deno. It expects the
portable PostgreSQL binaries in `.toolchain\validation\pgsql` and
`deno.exe` in `.toolchain\validation`.

Not covered: the app against a live Supabase project, FCM delivery, and the
UI on a phone. The v2 features (photos, replies, search, blocking, requests,
profile pictures, username changes, notifications) have no Dart unit tests
yet; their server side is covered by `rls_v2_test.sql`.

## Updating an existing install

1. `git pull`
2. Run the migrations you have not run yet in the SQL Editor (once each, in
   order): `20261115000000_bvm_v2_features.sql`,
   `20261116000000_bvm_v3_account_backup.sql`,
   `20261118000000_bvm_v4_rate_limits.sql`,
   `20261119000000_bvm_v5_inbox_quota.sql`,
   `20261122000000_bvm_v6_signup_limits.sql`, `20261201000000_bvm_v7_security.sql`
   (or simply run `supabase/bvm_all_in_one.sql` again).
3. Redeploy the Edge Functions (`scripts\deploy-functions.ps1`, add
   `-ServiceAccount <json>` only to replace the Firebase key).
4. Rebuild: `powershell -ExecutionPolicy Bypass -File scripts\build-apk.ps1 -SkipTests`
   and install the APK over the old one (same signing key). The local
   database upgrades itself to schema v3; chats and messages are kept.
   Installing over the old APK keeps everything; never uninstall first (that
   erases the chat history on that phone).
5. Unlock the app once on each phone: that creates the encrypted account
   backup. Only after that does a new sign-in restore passwords and contacts.

## Website and APK downloads

The site source is in `website/` (static HTML/CSS, no scripts or trackers).
`scripts\publish-website.ps1` builds it into `build\website` (privacy page
generated from `PRIVACY_POLICY.md`) and pushes it to a separate **public**
repository (`WEBSITE_REPO` in `.env`) served by GitHub Pages. With
`-ReleaseApk` it first uploads `dist\bvm-<version>-release.apk` as a GitHub
Release asset `bvm.apk`; the download button always points at
`https://github.com/<repo>/releases/latest/download/bvm.apk`. This repository
stays private; the public one only holds the generated site and the APKs.
`-BuildOnly` builds locally for a preview.

## Before real users

Work through [docs/GO_LIVE.md](docs/GO_LIVE.md): the decisions only you can
make (licence, operator details in the privacy policy), Supabase and Firebase
settings for production, the keep-alive job that stops a Free project from
being paused, backups, and a test plan on real phones.

## 7. Next milestones

* **M2, Google Play:** `scripts\build-aab.ps1`. See [docs/PLAY_RELEASE.md](docs/PLAY_RELEASE.md)
  (closed test with 12 testers for 14 days for new personal accounts, hosted
  privacy policy, Data safety answers, account-deletion web link).
* **M3, iOS:** see [docs/IOS.md](docs/IOS.md). Needs macOS, Xcode and the Apple
  Developer Program.

## Licensing

The encryption runs on the vodozemac core (Apache-2.0) through BVM's own
bindings in `native/bvm_olm`; no AGPL or GPL code is in the app, so it can be
distributed closed source (including on the App Store, licence-wise). The
Apache-2.0 and MIT licences still ask you to ship their notices:
- **Dart packages:** Flutter lists them in Settings > About automatically.
- **Rust crates:** shipped inside `libbvm_olm.so`; see `cargo metadata` in
  `native/bvm_olm`.

The last version with the AGPL bindings is the tag `agpl-vodozemac-1.0`, also
kept as the separate repository `projectversiononebvm`. `SOURCE_CODE_URL` in
`.env` is optional now.

`scripts\build-olm.ps1` builds the native library for arm64-v8a, armeabi-v7a
and x86_64 (the APK and AAB scripts run it). `scripts\test.ps1 -WithOlm`
builds a copy for this PC and runs the encryption tests against it.
