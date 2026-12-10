<p align="center">
  <img src="store/feature-graphic.png" alt="Amigos: private chat and calls" width="100%">
</p>

# Amigos: Private Chat & Calls

Amigos is a private messaging app for Android, built with Flutter and Firebase.
It has end-to-end encrypted chats, one-to-one and group voice and video calls,
stories, and groups. Your chats are stored on your phone, not on the server.

**Current version:** 1.5.1 (build 9). See the [release notes](release_notes_1.5.1.md).

**Get it on Google Play:** [com.chat.amigos](https://play.google.com/store/apps/details?id=com.chat.amigos)

## Screenshots

| | | |
|:---:|:---:|:---:|
| <img src="store/screenshots/amigos-1.png" width="240" alt="Private chats"> | <img src="store/screenshots/amigos-2.png" width="240" alt="Voice and video calls"> | <img src="store/screenshots/amigos-3.png" width="240" alt="Stories"> |
| Private, encrypted chats | Voice and video calls | Stories with polls and questions |
| <img src="store/screenshots/amigos-4.png" width="240" alt="Groups"> | <img src="store/screenshots/amigos-5.png" width="240" alt="Privacy and security"> | <img src="store/screenshots/amigos-6.png" width="240" alt="Sharing"> |
| Groups with admins and @mentions | Privacy controls | Voice notes, documents and live location |

## Features

**Private by design**
- End-to-end encrypted messages. Chats are kept in a local database on the phone, and the server only relays them.
- Private mode, which blocks screenshots in a chat, locked chats, app lock, view-once media and disappearing messages.
- Two-step verification PIN, with an optional recovery email.
- Profile photos, group photos and stories are stored encrypted.

**Chats**
- Text, photos and videos with captions, voice messages, documents, contacts, locations, live location, polls and checklists.
- Reply, react, forward, star, pin, edit and delete messages.
- Scheduled messages, message reminders, chat folders, Message yourself and chat wallpapers.
- Voice messages can be turned into text on the phone.
- Stickers can be made from your own photos.
- Message info shows when each person got and read a message.
- Export a chat, and share into Amigos from other apps.

**Groups**
- Admins, invite links, join requests, @mentions, shared albums and voice rooms.
- Leaving and removing members work the WhatsApp way. The chat stays on your phone, read-only, with "left", "removed" and "added" banners.

**Calls**
- One-to-one and group voice and video calls, using LiveKit and WebRTC.
- Screen sharing, call links and picture-in-picture.
- Ringback tone, Bluetooth headset support, and a "call again" or voice message option after a missed call.

**Stories**
- Photo, video and text stories that last 24 hours.
- Music, polls, questions, stickers and emoji reactions.
- Highlights, close friends, and private view and like counts that only the owner sees.

**Your data**
- Backup to your own Google Drive, with an optional password, and restore on a new phone.
- Several accounts on one phone.
- Storage usage for each chat.
- Delete your account in Settings.
- Available in English, Hindi and Marathi, with light and dark themes.

## Tech stack

| Part | What it uses |
|---|---|
| App | Flutter (Dart `^3.11.5`), Provider, sqflite for the local message database |
| Backend | Firebase Auth (phone sign-in), Cloud Firestore, Cloud Storage, Cloud Messaging, App Check, Crashlytics, Analytics |
| Server code | Cloud Functions for Firebase, Node 22 ([functions/index.js](functions/index.js)) |
| Calls | LiveKit (self-hosted, see [deploy/livekit](deploy/livekit/README.md)) and flutter_webrtc |
| Encryption | `cryptography` and `pointycastle` ([lib/services/e2e](lib/services/e2e)) |
| On-device AI | Whisper (voice to text), ML Kit subject segmentation (stickers) |
| Native code | [packages/amigos_native](packages/amigos_native), plus Android code in `android/app/src/main/java` |
| Website | Firebase Hosting ([hosting/public](hosting/public)): privacy policy, account deletion, app links |

## Project layout

```
lib/
  config/       colours, theme, routes, system bars
  l10n/         translations (English, Hindi, Marathi)
  models/       Firestore and local data models
  providers/    app state (auth)
  screens/      auth, chat, call, group, post (stories), profile, settings, ...
  services/     chat repository, E2E, calls, notifications, backup, stories, ...
  widgets/      shared UI pieces
functions/      Cloud Functions (push notifications, calls, invites, scheduled messages, clean-up)
packages/       amigos_native: Android plugin for the share sheet, video editing and other native helpers
hosting/        public website (Firebase Hosting)
deploy/livekit/ scripts to set up the LiveKit call server
store/          Play Store listing, release notes, feature graphic and screenshots
test/           unit tests
tools/          emulator helper scripts (Windows)
firestore.rules, storage.rules, firestore.indexes.json
```

## Getting started

### Requirements
- Flutter (stable channel) with Dart 3.11 or newer.
- Android SDK, with compile and target SDK 37.
- Node 22 and the Firebase CLI, for Cloud Functions and rules.
- Access to the Firebase project `amigos-2378`.

### Run the app
```bash
flutter pub get
flutter run
```

`android/app/google-services.json` and `lib/firebase_options.dart` point the app at the Firebase project.

### Release build
```bash
flutter build appbundle --release
```

The upload keystore and its passwords are kept outside this repository and must never be committed.

### Cloud Functions
```bash
cd functions
npm install
```

The functions read their secrets from `functions/.env`. This file is ignored by git and must not be committed. It holds:
- the LiveKit URL, key and secret;
- the auth API key.

Deploy only the functions you changed:
```bash
firebase deploy --only functions:onNewGroupMessage
```

### Rules and indexes
```bash
firebase deploy --only firestore:rules,firestore:indexes,storage
```

### Tests
```bash
flutter analyze
flutter test
```

## Releasing
1. Bump `version:` in [pubspec.yaml](pubspec.yaml).
2. Write the release notes:
   - the full notes in `release_notes_<version>.md`;
   - the Play Console "What's new" text in `store/release_notes_<version>.txt`.
3. Deploy any changed rules and functions before or with the release. Each release note's upgrade notes list them.
4. Build the app bundle and upload it in the Play Console. The store text is in [store/play_listing.md](store/play_listing.md).

## Links
- Privacy policy: https://amigos-2378.web.app/privacy
- Play Store listing text: [store/play_listing.md](store/play_listing.md)
