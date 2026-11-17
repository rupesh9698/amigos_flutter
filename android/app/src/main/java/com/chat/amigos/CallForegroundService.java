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
    private static final String CHANNEL_ID = "call_foreground_channel";
    private static final int NOTIF_ID = 88888;

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent == null)
            return START_NOT_STICKY;

        String action = intent.getAction();
        boolean screen = ACTION_SCREEN_ON.equals(action);
        if (ACTION_START.equals(action) || screen || ACTION_SCREEN_OFF.equals(action)) {
            createChannelIfNeeded();
            Notification notification = new NotificationCompat.Builder(this, CHANNEL_ID)
                    .setContentTitle(screen ? "Sharing your screen" : "Call in progress")
                    .setContentText("Tap to return to call")
                    .setSmallIcon(R.mipmap.ic_launcher).setOngoing(true).setPriority(NotificationCompat.PRIORITY_HIGH)
                    .build();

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

    private void createChannelIfNeeded() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationChannel ch = new NotificationChannel(CHANNEL_ID, "Active Call",
                    NotificationManager.IMPORTANCE_LOW);
            getSystemService(NotificationManager.class).createNotificationChannel(ch);
        }
    }

    @Nullable
    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }
}