package com.chat.amigos;

import android.app.PictureInPictureParams;
import android.content.Intent;
import android.content.res.Configuration;
import android.os.Build;
import android.os.Bundle;
import android.util.Rational;

import androidx.activity.EdgeToEdge;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import io.flutter.embedding.android.FlutterFragmentActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.MethodChannel;

public class MainActivity extends FlutterFragmentActivity {

    private static final String CHANNEL = "amigos/pip";
    public static boolean isCallActive = false;
    /** Picture-in-picture only for video calls: a voice call has nothing to show. */
    public static boolean pipAllowed = false;

    /** The ongoing-call notification (PipService.showCallNotification). */
    private static final int CALL_NOTIFICATION = 99999;

    private MethodChannel channel;

    /**
     * A screen of another app is open for a result (photo picker, camera…):
     * the call must not shrink into picture-in-picture for that, and an app
     * update must not be installed.
     */
    private boolean waitingForResult = false;

    /** Reads the sign-in code from the SMS (see SmsCodeReader). */
    private final SmsCodeReader smsReader = new SmsCodeReader(this);

    @Override
    protected void onCreate(@Nullable Bundle savedInstanceState) {
        // Edge-to-edge on every Android version (it is the default from
        // Android 15); Flutter pads its content for the system bars.
        EdgeToEdge.enable(this);
        super.onCreate(savedInstanceState);
    }

    @Override
    public void configureFlutterEngine(@NonNull FlutterEngine flutterEngine) {
        super.configureFlutterEngine(flutterEngine);

        channel =
                new MethodChannel(flutterEngine.getDartExecutor().getBinaryMessenger(), CHANNEL);
        channel.setMethodCallHandler((call, result) -> {
                    switch (call.method) {
                        case "readSmsCode" -> smsReader.start(result);
                        case "cancelSmsCode" -> {
                            smsReader.finish(null);
                            result.success(null);
                        }
                        case "enterPipMode" -> {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                PictureInPictureParams params = new PictureInPictureParams.Builder()
                                        .setAspectRatio(new Rational(9, 16)).build();
                                enterPictureInPictureMode(params);
                                result.success(null);
                            } else {
                                result.error("UNAVAILABLE", "PiP not available", null);
                            }
                        }
                        case "setCallActive" -> {
                            // true/false, or {active, pip}: pip only for video.
                            if (call.arguments instanceof java.util.Map) {
                                java.util.Map<?, ?> args = (java.util.Map<?, ?>) call.arguments;
                                isCallActive = Boolean.TRUE.equals(args.get("active"));
                                pipAllowed = isCallActive && Boolean.TRUE.equals(args.get("pip"));
                            } else {
                                isCallActive = Boolean.TRUE.equals(call.arguments);
                                pipAllowed = isCallActive;
                            }
                            updateAutoPip();
                            result.success(null);
                        }
                        case "startCallService" -> {
                            Intent serviceIntent = new Intent(this, CallForegroundService.class);
                            serviceIntent.setAction(CallForegroundService.ACTION_START);
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                startForegroundService(serviceIntent);
                            } else {
                                startService(serviceIntent);
                            }
                            result.success(null);
                        }
                        case "setScreenShare" -> {
                            boolean on = Boolean.TRUE.equals(call.arguments);
                            Intent serviceIntent = new Intent(this, CallForegroundService.class);
                            serviceIntent.setAction(on
                                    ? CallForegroundService.ACTION_SCREEN_ON
                                    : CallForegroundService.ACTION_SCREEN_OFF);
                            try {
                                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                    startForegroundService(serviceIntent);
                                } else {
                                    startService(serviceIntent);
                                }
                                result.success(true);
                            } catch (Exception e) {
                                result.error("screen_share", e.getMessage(), null);
                            }
                        }
                        case "stopCallService" -> {
                            Intent serviceIntent = new Intent(this, CallForegroundService.class);
                            serviceIntent.setAction(CallForegroundService.ACTION_STOP);
                            startService(serviceIntent);
                            result.success(null);
                        }
                        case "setSecure" -> {
                            // Blocks screenshots and screen recording (and
                            // blanks the app in the recents list) while on.
                            boolean on = Boolean.TRUE.equals(call.arguments);
                            runOnUiThread(() -> {
                                if (on) {
                                    getWindow().addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE);
                                } else {
                                    getWindow().clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE);
                                }
                            });
                            result.success(null);
                        }
                        case "mediaDir" -> {
                            // Android/media/<package>: no permission needed,
                            // kept on uninstall (like WhatsApp's folder).
                            java.io.File[] dirs = getExternalMediaDirs();
                            java.io.File dir = dirs.length > 0 ? dirs[0] : null;
                            if (dir != null && !dir.exists()) dir.mkdirs();
                            result.success(dir == null ? null : dir.getAbsolutePath());
                        }
                        case "fromPlayStore" -> {
                            // Play Integrity only vouches for builds Play
                            // installed; others (emulator, adb) need reCAPTCHA.
                            String installer = null;
                            try {
                                if (Build.VERSION.SDK_INT >= 30) {
                                    installer = getPackageManager()
                                        .getInstallSourceInfo(getPackageName())
                                        .getInstallingPackageName();
                                } else {
                                    installer = getPackageManager()
                                        .getInstallerPackageName(getPackageName());
                                }
                            } catch (Exception ignored) {
                            }
                            result.success("com.android.vending".equals(installer));
                        }
                        case "startRingtone" -> {
                            CallRingtone.start(this);
                            result.success(null);
                        }
                        case "stopRingtone" -> {
                            CallRingtone.stop();
                            result.success(null);
                        }
                        case "messageAlert" -> {
                            CallMessageAlert.play(this);
                            result.success(null);
                        }
                        case "refreshBluetooth" ->
                                result.success(BluetoothAudioFix.refresh(this));
                        case "audioOutputs" -> result.success(CallAudio.list(this));
                        case "selectAudioOutput" ->
                                result.success(CallAudio.select(this, (String) call.arguments));
                        case "resetAudioOutput" -> {
                            CallAudio.reset(this);
                            result.success(null);
                        }
                        case "watchAudioOutputs" -> {
                            if (Boolean.TRUE.equals(call.arguments)) {
                                CallAudio.watch(this,
                                        () -> channel.invokeMethod("audioOutputsChanged", null));
                            } else {
                                CallAudio.unwatch(this);
                            }
                            result.success(null);
                        }
                        case "isPicking" -> result.success(waitingForResult);
                        case "isPhoneLocked" -> {
                            android.app.KeyguardManager keyguard =
                                    getSystemService(android.app.KeyguardManager.class);
                            result.success(keyguard != null && keyguard.isKeyguardLocked());
                        }
                        case "moveToBackground" -> {
                            moveTaskToBack(true);
                            result.success(null);
                        }
                        default -> result.notImplemented();
                    }
                });
    }

    /** Android 12+: a video call shrinks smoothly with the home gesture. */
    private void updateAutoPip() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return;
        try {
            setPictureInPictureParams(new PictureInPictureParams.Builder()
                    .setAspectRatio(new Rational(9, 16))
                    .setAutoEnterEnabled(pipAllowed && !waitingForResult)
                    .setSeamlessResizeEnabled(true)
                    .build());
        } catch (IllegalStateException ignored) {
            // Picture-in-picture is switched off for the app.
        }
    }

    // The call's small window: Flutter shows the call full screen when the
    // window's own full-screen button was used, and keeps it small when the
    // app was opened some other way (its icon, a notification, a link).

    @Override
    public void onPictureInPictureModeChanged(boolean inPip, @NonNull Configuration config) {
        super.onPictureInPictureModeChanged(inPip, config);
        tellFlutter("pipChanged", inPip);
    }

    @Override
    protected void onNewIntent(@NonNull Intent intent) {
        // Before super: plugins handle a tapped notification there.
        boolean call = intent.getIntExtra("notificationId", 0) == CALL_NOTIFICATION;
        tellFlutter(call ? "callOpened" : "appOpened", null);
        super.onNewIntent(intent);
    }

    private void tellFlutter(String event, @Nullable Object value) {
        if (channel != null) channel.invokeMethod(event, value);
    }

    @Override
    @SuppressWarnings("deprecation")
    public void startActivityForResult(@NonNull Intent intent, int requestCode,
            @Nullable Bundle options) {
        if (requestCode >= 0) {
            waitingForResult = true;
            if (pipAllowed) updateAutoPip();
        }
        super.startActivityForResult(intent, requestCode, options);
    }

    @Override
    protected void onResume() {
        super.onResume();
        if (waitingForResult) {
            waitingForResult = false;
            if (pipAllowed) updateAutoPip();
        }
    }

    @Override
    public void onUserLeaveHint() {
        super.onUserLeaveHint();
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && pipAllowed && !waitingForResult) {
            PictureInPictureParams params = new PictureInPictureParams.Builder().setAspectRatio(new Rational(9, 16))
                    .build();
            enterPictureInPictureMode(params);
        }
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, @Nullable Intent data) {
        if (smsReader.onActivityResult(requestCode, resultCode, data)) return;
        super.onActivityResult(requestCode, resultCode, data);
    }

    @Override
    protected void onDestroy() {
        smsReader.finish(null);
        CallRingtone.stop();
        CallAudio.unwatch(this);
        super.onDestroy();
    }
}
