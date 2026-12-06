package com.chat.amigos;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.content.Intent;
import android.os.Build;
import android.os.IBinder;

import androidx.annotation.Nullable;
import androidx.core.app.NotificationCompat;

public class CallForegroundService extends Service {

    public static final String ACTION_START = "START_CALL";
    public static final String ACTION_STOP = "STOP_CALL";
    /** Screen sharing started: Android needs the mediaProjection type too. */
    public static final String ACTION_SCREEN_ON = "SCREEN_SHARE_ON";
    public static final String ACTION_SCREEN_OFF = "SCREEN_SHARE_OFF";
    // The same notification as the call controls posted from Flutter
    // (PipService.showCallNotification: id 99999 on "amigos_ongoing_call"). The
    // service takes it over instead of adding a second "Call in progress"
    // notification; Flutter's updates (Mute, output, End) replace its content.
    private static final String CHANNEL_ID = "amigos_ongoing_call";
    private static final int NOTIF_ID = 99999;

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent == null)
            return START_NOT_STICKY;

        String action = intent.getAction();
        boolean screen = ACTION_SCREEN_ON.equals(action);
        if (ACTION_START.equals(action) || screen || ACTION_SCREEN_OFF.equals(action)) {
            createChannelIfNeeded();
            Notification notification = currentCallNotification();
            if (notification == null) {
                // Flutter has not posted the call controls yet; they replace
                // this in a moment (same id).
                notification = new NotificationCompat.Builder(this, CHANNEL_ID)
                        .setContentTitle(screen ? "Sharing your screen" : "Call")
                        .setSmallIcon(R.drawable.ic_notification)
                        .setOngoing(true)
                        .setSilent(true)
                        .setPriority(NotificationCompat.PRIORITY_HIGH)
                        .setCategory(NotificationCompat.CATEGORY_CALL)
                        .build();
            }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                int types = android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE;
                if (screen) {
                    // Only allowed once the user has agreed to the capture prompt.
                    types |= android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION;
                }
                startForeground(NOTIF_ID, notification, types);
            } else {
                startForeground(NOTIF_ID, notification);
            }
        } else if (ACTION_STOP.equals(action)) {
            stopForeground(true);
            stopSelf();
        }

        return START_NOT_STICKY;
    }

    /** The call controls notification already showing, if any. */
    @Nullable
    private Notification currentCallNotification() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return null;
        try {
            for (android.service.notification.StatusBarNotification n :
                    getSystemService(NotificationManager.class).getActiveNotifications()) {
                if (n.getId() == NOTIF_ID && n.getTag() == null) return n.getNotification();
            }
        } catch (Exception ignored) {
        }
        return null;
    }

    private void createChannelIfNeeded() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationManager nm = getSystemService(NotificationManager.class);
            // Same settings Flutter uses for it: shown with the important
            // notifications (not under "Silent"), but without a sound.
            if (nm.getNotificationChannel(CHANNEL_ID) == null) {
                NotificationChannel channel = new NotificationChannel(CHANNEL_ID,
                        "Ongoing calls", NotificationManager.IMPORTANCE_DEFAULT);
                channel.setDescription("The call you are on: mute, sound output, end");
                channel.setSound(null, null);
                channel.enableVibration(false);
                nm.createNotificationChannel(channel);
            }
            // Old channels: the separate "Active Call" one, and the low
            // (silent) "Call Controls" one.
            nm.deleteNotificationChannel("call_foreground_channel");
            nm.deleteNotificationChannel("call_channel");
        }
    }

    @Nullable
    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }
}