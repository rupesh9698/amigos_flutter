# Amigos 1.5.0 (8) — release notes

Changes since 1.4.0 (7).

## Play Console "What's new" (en-US, under 500 characters)

```
<en-US>
New in 1.5.0:
• Chat folders, scheduled messages and message reminders
• Message yourself, shared albums and checklists
• Group voice rooms and screen sharing in group calls
• Music and emoji reactions on stories
• Delivery and read times in Message info
• Edit photo and video captions
• Export a chat; call history is now backed up
• Large files resume after a network drop
• Missed call? Call again or leave a voice message
• Better Bluetooth audio, notifications and many fixes
</en-US>
```

## Full changelog

### New features
- **Chat folders.** You can make up to 10 folders, such as Family or Work. Each folder shows its unread count. Long-press a folder to edit it.
- **Scheduled messages.** Long-press Send to pick a time. Under Menu → Scheduled messages you can send now, change the time or cancel. Mentions and link previews are kept.
- **Message reminders.** You can get a reminder about any message later.
- **Message yourself.** A private chat for notes, links and files.
- **Shared albums** in groups.
- **Shared checklists.** Everyone can tick items and add new ones.
- **Music on stories.**
- **Story reactions.** Send a quick emoji reaction to a story. It arrives in the chat as "Reacted".
- **Group voice rooms.** These are always-open audio rooms in a group. They come with a notification that has Mute, Speaker and Leave buttons.
- **Screen sharing in group calls.** The shared screen fills the top of the call and everyone else appears in a strip below.
- **Call recording notice.** Everyone in the call is told when someone starts recording.
- **Missed call options.** When a call isn't answered or is declined, you can call again or record a voice message right away.
- **Message info with times.** Shows when each message was delivered and read, per person, plus "Not delivered yet".
- **Export chat.** Share a chat as a text file, with or without its media (the latest 100 files).
- **Chat wallpapers.**
- **Media editor.** Crop, rotate and edit videos before you send them.
- **Share to Amigos.** Share text, links, photos and files from other apps. A single photo or video can go straight to your story.
- **Full emoji picker,** with your recent emojis first.

### Improvements
- Failed messages are retried automatically when you're back online.
- Downloads of large files resume where they stopped, and uploads of files of 20 MB or more do the same. This also works after the app is closed.
- @mentions now reach you even in a muted group, with "X mentioned you in Group".
- You can edit the caption of a photo or video you sent.
- Voice rooms switch to a connected Bluetooth or wired headset automatically. When there are several outputs, you can choose one.
- Bluetooth headsets now show up in calls straight after you grant the "Nearby devices" permission.
- You hear a ringback tone while the other phone rings. Incoming calls use your phone's ringtone and follow silent and vibrate mode.
- Backups now include call history and chat folders. Restore stays compatible with older backups.
- Profile and group photos and stories are stored encrypted.
- Sign-in codes are read from SMS more reliably.
- The call notification no longer appears twice. Call notifications always make a sound.
- Edge-to-edge display on Android 15, and thinner, cleaner borders in every theme.
- Blocking works like unfriending: the chat history stays, and a blocked person can't send you a friend request.
- Blocked people are listed in Settings → Privacy → Messaging.
- A loader shows while you log out.
- "Clear all" in Notifications deletes every notification, both the list and what the app shows in the notification shade. An ongoing or incoming call and reminders aren't affected.
- The bell opens Notifications even when you tap its unread count; the count used to swallow the tap.
- Leaving a group works like WhatsApp: the chat stays on your phone, read-only, with no new messages, notifications or calls. The only admin picks a new admin before leaving; the last member just leaves. Every admin can now exit a group too.
- Groups show "Asha created group “Trip”", "Asha left", "You removed Ravi", "Asha added you" and "joined using the invite link" banners in the chat. A group you left reads "You left" or "Ravi removed you" in the chat list.
- Story views are counted when the story is seen in the Stories feed too, and liking or unliking no longer changes the view count.
- Any group can be deleted from your phone like a chat: long-press it in the chat list → Delete. If you're still a member, a new message brings it back, without the old history. Group info now shows only Exit group (and Add Members for admins).

### Bug fixes
- Fixed profile photos not showing, or showing grey, for you or your friends after an update or a restart.
- Fixed a crash on the OTP screen on some phones (Realme, Motorola).
- Fixed lists that stayed empty when the app was opened from a notification or a share.
- Fixed chat selection icons not appearing on a second long-press.
- Fixed the background colour of the empty Friends screen.
- Fixed the voice room notification sometimes losing its buttons.
- Fixed scheduled messages losing mentions and link previews.
- Fixed sends and downloads staying failed when the network came back but wasn't ready yet. They're now retried three times over about 25 seconds.
- Fixed a reply to a text story showing a video icon instead of the story.
- Your profile photo and your groups' photos from 1.4.0 are kept: they're encrypted the new way the first time you open 1.5.0.
- Downloading files show a percentage. While a document uploads, the progress ring no longer covers the file name.
- The chat header shows "Waiting for network…" instead of "online" while your phone is offline.
- Fixed the friend request notification staying after you accept or decline the request.
- Fixed the keyboard opening again on the group name after choosing members.
- Fixed the selected count in the chat list showing as "1 …".
- Removed the home screen widgets, which didn't update while the app was closed.
- Stability and performance improvements.

## Upgrade notes (1.4.0 → 1.5.0)
- No local database migration. The database version is still 3, and new data goes in the existing key/value table.
- New message fields are ignored by 1.4.0:
  - checklists arrive as polls;
  - story reactions arrive as story replies;
  - backups with call history restore normally.
- Server pieces that must be deployed before or with the release:
  - the Firestore rules (scheduledMessages update rule);
  - the `onNewGroupMessage` function (the mention flag in the push).
- Profile and group photos: 1.5.0 shows only encrypted photos. On first start it encrypts your own photo from 1.4.0 (`profilePic`) and the photos of groups you admin (`image`), once per account (`PhotoMigration`). Until a 1.4.0 user updates, people on 1.5.0 see their initials instead of their photo.
- After the new `storage.rules` are deployed, phones still on 1.4.0 can't change their profile photo (the old `profile_pictures/<uid>.jpg` path is closed). They can after updating.
- People on 1.4.0 can't open encrypted photos and stories from people on 1.5.0, and see a blank picture instead.
- Home screen widgets were removed. A widget already on the home screen shows "Can't load widget" until it's removed.
- Notification channels: "Ongoing calls" and "Friend requests" are new channels, and the old `call_channel` and `amigos_friends` are deleted on first start. A user's custom settings for those two don't carry over.
