package com.chat.amigos;

import android.content.Context;
import android.media.AudioAttributes;
import android.media.AudioManager;
import android.media.Ringtone;
import android.media.RingtoneManager;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.VibrationEffect;
import android.os.Vibrator;
import android.os.VibratorManager;

/**
 * The phone's own ringtone, looping, while the incoming-call screen is up
 * (the ringing notification is dismissed once the app shows that screen).
 * Follows the ringer switch: silent mode stays silent, vibrate mode only
 * vibrates.
 */
final class CallRingtone {
    private static Ringtone ringtone;
    private static Vibrator vibrator;
    private static final Handler handler = new Handler(Looper.getMainLooper());
    private static Runnable replay;

    private CallRingtone() {}

    static synchronized void start(Context context) {
        stop();
        Context app = context.getApplicationContext();
        AudioManager audio = (AudioManager) app.getSystemService(Context.AUDIO_SERVICE);
        int mode = audio == null ? AudioManager.RINGER_MODE_NORMAL : audio.getRingerMode();
        if (mode == AudioManager.RINGER_MODE_SILENT) return;

        if (mode == AudioManager.RINGER_MODE_NORMAL) {
            try {
                Uri uri = RingtoneManager.getActualDefaultRingtoneUri(
                        app, RingtoneManager.TYPE_RINGTONE);
                if (uri == null) {
                    uri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE);
                }
                Ringtone r = RingtoneManager.getRingtone(app, uri);
                if (r != null) {
                    r.setAudioAttributes(new AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                            .build());
                    if (Build.VERSION.SDK_INT >= 28) {
                        r.setLooping(true);
                    } else {
                        // No looping before Android 9: start again when done.
                        replay = new Runnable() {
                            @Override
                            public void run() {
                                Ringtone current = ringtone;
                                if (current == null) return;
                                if (!current.isPlaying()) current.play();
                                handler.postDelayed(this, 1000);
                            }
                        };
                        handler.postDelayed(replay, 1000);
                    }
                    r.play();
                    ringtone = r;
                }
            } catch (Exception ignored) {
            }
        }

        try {
            Vibrator v;
            if (Build.VERSION.SDK_INT >= 31) {
                VibratorManager vm = (VibratorManager) app.getSystemService(
                        Context.VIBRATOR_MANAGER_SERVICE);
                v = vm == null ? null : vm.getDefaultVibrator();
            } else {
                v = (Vibrator) app.getSystemService(Context.VIBRATOR_SERVICE);
            }
            if (v != null && v.hasVibrator()) {
                long[] pattern = {0, 800, 600, 800, 1400};
                if (Build.VERSION.SDK_INT >= 26) {
                    v.vibrate(VibrationEffect.createWaveform(pattern, 0),
                            new AudioAttributes.Builder()
                                    .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                                    .build());
                } else {
                    v.vibrate(pattern, 0);
                }
                vibrator = v;
            }
        } catch (Exception ignored) {
        }
    }

    static synchronized void stop() {
        if (replay != null) {
            handler.removeCallbacks(replay);
            replay = null;
        }
        if (ringtone != null) {
            try {
                ringtone.stop();
            } catch (Exception ignored) {
            }
            ringtone = null;
        }
        if (vibrator != null) {
            try {
                vibrator.cancel();
            } catch (Exception ignored) {
            }
            vibrator = null;
        }
    }
}
