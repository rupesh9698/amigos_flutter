package com.chat.amigos;

import android.app.PictureInPictureParams;
import android.content.Intent;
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

        MethodChannel channel =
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
                            // Android 12+: a video call goes into picture-in-picture
                            // smoothly with the home gesture.
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                                setPictureInPictureParams(new PictureInPictureParams.Builder()
                                        .setAspectRatio(new Rational(9, 16))
                                        .setAutoEnterEnabled(pipAllowed)
                                        .setSeamlessResizeEnabled(true)
                                        .build());
                            }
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
                        case "moveToBackground" -> {
                            moveTaskToBack(true);
                            result.success(null);
                        }
                        default -> result.notImplemented();
                    }
                });
    }

    @Override
    public void onUserLeaveHint() {
        super.onUserLeaveHint();
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && pipAllowed) {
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
