# BVM Privacy Policy

Last updated: 2 January 2027. The rules for using BVM are in the Terms of Use.

## Summary

BVM is a 1-to-1 messenger for text, photos, voice messages, files and shared
locations. Messages are end-to-end encrypted on your
phone before they leave it. Your chat history is stored only on your phone and
on the phone of the person you talk to, never on our servers. We cannot read
your messages.


## Who is responsible

BVM, bvm.apps.official@gmail.com

## What we store on our servers, and why

| Data | Purpose | How it is stored | How long |
|---|---|---|---|
| E-mail address | Sign-in with one-time codes | Our sign-in service, not visible to other users | Until you delete your account; deleted after 24 hours if you request a code but never finish registering |
| Phone number | Collected at registration; verification is planned for a later version | Encrypted (AES-256) in a database area that is not reachable through the API. Never shown to other users; only the operator can decrypt it, and only to handle abuse reports or legal requests | Until you delete your account |
| Username | Lets other people find you; this is the only thing others can search for | Public directory | Until you delete your account |
| Public encryption keys | Let other phones start an encrypted chat with you | Public directory | Until you delete your account or reinstall |
| Encrypted message envelopes | Delivery to the recipient's phone | Ciphertext only; deleted as soon as the recipient's phone has received it, at the latest after 30 days (earlier for messages with an auto-delete timer, receipts after 3 days, and everything waiting for a phone that has not connected for 30 days) | Minutes to at most 30 days |
| Last fetch time | Deleting undelivered envelopes for phones that stopped connecting | One time stamp per account, updated at most hourly | Until you delete your account |
| Encrypted photo, voice message and file parts | Delivery of photos, voice messages and files | Ciphertext only, like messages; photos are stripped of location and camera data on your phone before encryption | Until delivered, at most 7 days |
| Encrypted typing signals | Showing "typing…" to the person you are writing to (you can turn this off in Settings) | Ciphertext only, like receipts; they reveal to our servers that you are writing to someone, as any message does | Deleted when delivered; otherwise they expire after a minute and are deleted within a few minutes |
| Encrypted profile picture | Showing your picture to people you chat with | Ciphertext only, sent to each of your chats like a message; we cannot see it and do not keep it | Until delivered |
| Username change time | Limiting changes to one per 24 hours | Directory | Until you delete your account |
| Your block list | Not delivering messages from people you blocked | Who blocked whom; not visible to other users and the blocked person is not told | Until you unblock or delete your account |
| Reports | Restricting accounts that several people report, and reviewing them for suspension | Who reported whom and when; contains no messages | Until either account is deleted |
| Banned e-mail addresses | Keeping suspended spammers and throw-away addresses out | Only a SHA-256 hash of the address, plus a list of banned domains | Indefinitely |
| Inbox token | Letting your phone ask "are messages waiting?" for notifications while the app is closed | Only a hash of a random token; the check (about every 15 minutes) reveals to our provider's logs that your phone is online | Until you move to another phone or delete your account |
| Encrypted account backup | Keeping your app passwords, name, profile picture and contact list when you sign in on a new phone | Encrypted on your phone with a key derived from your app password; we cannot read it. Contains no messages | Until you delete your account (replaced on every change) |
| Push address (an installation ID issued by the push service) | Waking the recipient's phone with a "you have a message" signal that contains no content | Not visible to other users | Until you delete your account |

Our infrastructure providers process technical data such as IP addresses and
request times in their logs to operate the service: a cloud hosting provider
(database, sign-in and message relay) and the Android push notification
service (the content-free wake-up signal). They act on our behalf, only for
running BVM, and may be located outside your country. Write to us for their
names.

## What we do not collect

- The content of your messages (we only ever handle ciphertext).
- Your chat history.
- Your contacts or address book.
- Your location. If you share your location in a chat, your phone reads it
  once and sends it end-to-end encrypted to that person only; we cannot read
  it, and BVM never reads your location in the background.
- Recordings from your microphone, other than voice messages you record and
  send (end-to-end encrypted, like any message).
- Online status or "last seen".
- Analytics, advertising identifiers or tracking.
- Your app passwords. Both the main and the optional secondary password are
  checked on your phone only and are never sent to us (the account backup is
  locked with them on your phone before upload).
- Your display name in readable form. It is sent end-to-end encrypted to the
  people you chat with, and stored only inside the encrypted backup.

## Data on your phone

Chats, keys and settings are kept in an encrypted database (SQLCipher) whose
key is protected by the Android Keystore. App data is excluded from cloud
backups and device transfers. Screenshots and screen recording are blocked.

When you open a received file in another app, BVM gives that app a temporary
decrypted copy in BVM's private storage; the copies are deleted when BVM
starts or locks. A file you save to your phone is stored outside BVM, where
BVM no longer protects it. A view-once photo is not kept on the sender's
phone and is deleted from the recipient's phone when it is opened (or after
14 days unopened).

## Permissions

- **Microphone**: only while you record a voice message.
- **Location**: only when you tap "Location" in a chat, once, while BVM is
  open. Never in the background.
- **Notifications**: for the "New message" alert, which never shows who wrote
  or what.

Photos and files are chosen with the system pickers, so BVM has no access to
your other photos or files.

## Auto-delete and remote deletion

If you turn on the auto-delete timer in a chat, new messages are deleted from
both phones when the timer runs out. Some features (auto-delete, wipe
commands) also delete messages on the other person's phone; this depends on
the other phone running an unmodified BVM app.

## Your rights

You can delete your account at any time in Settings > Delete my account. This
removes your directory entry, keys, push address, inbox token, encrypted phone
number, e-mail address, block list, reports and undelivered messages from
our servers, and erases all BVM data on your phone. If your account was
suspended for spam, the hash of its e-mail address stays on the ban list. Copies that the people you chatted with keep on their own
phones are not affected.

You can also request deletion without the app at bvm.apps.official@gmail.com. Depending on
where you live you may have further rights (access, correction, objection,
complaint to a data protection authority). Contact us at bvm.apps.official@gmail.com.

## Donations

The version of BVM downloaded from the BVM website can open a donation page
in your browser (Settings > Support BVM); the version from Google Play has
no donation link. That page is run by a payment provider, under its own
privacy policy; BVM does not receive your payment details and does not
record in the app whether you donated. Donating unlocks nothing and changes
nothing about how your data is handled.

## Children

BVM is not intended for children. You must be at least 13 years old to use
it, or older if the law of your country sets a higher minimum age for using
online services without a parent's consent (for example 16 in some countries
of the European Union). We do not knowingly collect data from children under
that age. If you believe a child has created an account, write to
bvm.apps.official@gmail.com and we will delete it.

## Changes

We will announce material changes in the app before they take effect.
