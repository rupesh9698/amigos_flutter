package com.chat.amigos;

import android.content.Context;
import android.media.AudioAttributes;
import android.media.AudioManager;
import android.media.ToneGenerator;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.VibrationEffect;
import android.os.Vibrator;
import android.os.VibratorManager;

/**
 * A message arrived while a call fills the screen: two short vibrations
 * and a soft tone where the call is heard (earpiece, speaker or headset).
 */
final class CallMessageAlert {
    /** Of 100: under the voice of the call. */
    private static final int VOLUME = 40;

    private static ToneGenerator tone;
    private static final Handler handler = new Handler(Looper.getMainLooper());

    private CallMessageAlert() {}

    static void play(Context context) {
        vibrate(context.getApplicationContext());
        playTone();
    }

    private static void vibrate(Context app) {
        AudioManager audio = (AudioManager) app.getSystemService(Context.AUDIO_SERVICE);
        if (audio != null && audio.getRingerMode() == AudioManager.RINGER_MODE_SILENT) return;
        try {
            Vibrator v;
            if (Build.VERSION.SDK_INT >= 31) {
                VibratorManager vm = (VibratorManager) app.getSystemService(
                        Context.VIBRATOR_MANAGER_SERVICE);
                v = vm == null ? null : vm.getDefaultVibrator();
            } else {
                v = (Vibrator) app.getSystemService(Context.VIBRATOR_SERVICE);
            }
            if (v == null || !v.hasVibrator()) return;
            long[] pattern = {0, 70, 90, 70};
            if (Build.VERSION.SDK_INT >= 26) {
                v.vibrate(VibrationEffect.createWaveform(pattern, -1),
                        new AudioAttributes.Builder()
                                .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                                .build());
            } else {
                v.vibrate(pattern, -1);
            }
        } catch (Exception ignored) {
        }
    }

    private static void playTone() {
        release();
        try {
            ToneGenerator t = new ToneGenerator(AudioManager.STREAM_VOICE_CALL, VOLUME);
            tone = t;
            t.startTone(ToneGenerator.TONE_PROP_ACK, 300);
            handler.postDelayed(CallMessageAlert::release, 700);
        } catch (RuntimeException ignored) {
            // No audio track to spare: the vibration and the banner remain.
        }
    }

    private static void release() {
        handler.removeCallbacksAndMessages(null);
        ToneGenerator t = tone;
        tone = null;
        if (t != null) t.release();
    }
}
