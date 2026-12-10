# Amigos 1.5.1 (9) — release notes

Changes since 1.5.0 (8).

## Play Console "What's new" (en-US, under 500 characters)

```
<en-US>
New in 1.5.1:
• Use Amigos during a call, with video in a small window you can resize
• See messages during a call and reply without leaving it
• Calls now show in the chat
• People show with the name in your contacts
• Search a phone number to find or invite someone
• Pull down in Chats for archived and locked chats
• Pictures in more notifications
• Deleted chats stay deleted after a backup and restore
• Fixed missing photos and many other bugs
</en-US>
```

## Full changelog

### New features
- **Use Amigos during a call.** Press Back or the minimize button and the call carries on. A bar at the top lets you mute, hang up or go back to the call. It follows the light or dark theme.
- **Small video window.** A minimized video call stays on screen in a small window. Drag it anywhere, or resize it with two fingers or from its corner.
- **Messages during a call.** New messages appear at the top of the call screen with a short vibration and a soft tone, and you can reply from there. The chat button opens the chat while the call goes on. This works in one-to-one and group calls.
- **Calls in the chat.** Voice and video calls now appear in the chat among the messages, including missed calls. Tap one to call back.
- **Contact names.** People saved in your contacts show with the name you gave them. The names stay on your phone.
- **Find someone by phone number.** Search for a full number to find its owner on Amigos, or invite them by SMS.
- **Phone numbers in messages** can be tapped.
- **Update banner.** Shows when an update is downloading, when it's ready to install and, after the update, what's new.

### Improvements
- Archived and Locked chats are hidden in the chat list until you pull it down.
- Tap someone on the Friend Requests screen to see their profile.
- "You're now an admin" appears in the group chat for the person who became an admin.
- Notifications without a profile picture show the first letter of the name, or the Amigos icon. Calls, friend requests and stories now have a picture too.
- Picture-in-picture shows the other person, with your own camera in a small corner view.
- Clearing the Calls tab leaves calls in their chats, and removing a call from a chat leaves it in the Calls tab.
- If you decline an update, Amigos no longer asks every time it starts.

### Bug fixes
- Fixed deleted chats, groups and messages coming back after a backup and restore.
- Fixed "Photo not available" for photos opened from a notification. Photos that earlier versions saved in the wrong place are moved back.
- Fixed group photos missing from notifications.
- Fixed missed calls not being listed if the app was closed.
- Fixed the loader on the account deletion screen being off-center.
- Other fixes and stability improvements.

## Upgrade notes (1.5.0 → 1.5.1)
- The local database moves from version 3 to 4 on first start (a new `hidden` column on `calls`). Messages are untouched.
- Android's own app backup is now off (`allowBackup="false"`). After a reinstall, chats come back only from the Amigos backup.
- A backup made before 1.5.1 can still bring deleted items back. Make a new one after updating.
- "You're now an admin" is stored in a new group field, `adminEvents`, which 1.5.0 ignores.
- Nothing has to be deployed: the Cloud Functions and the Firestore and Storage rules haven't changed.
