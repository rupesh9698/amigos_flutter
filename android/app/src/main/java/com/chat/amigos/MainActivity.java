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

        new MethodChannel(flutterEngine.getDartExecutor().getBinaryMessenger(), CHANNEL)
                .setMethodCallHandler((call, result) -> {
                    switch (call.method) {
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
                            // ← ADD this case
                            isCallActive = (boolean) call.arguments;
                            // Android 12+: go into picture-in-picture smoothly
                            // with the home gesture while a call is on.
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                                setPictureInPictureParams(new PictureInPictureParams.Builder()
                                        .setAspectRatio(new Rational(9, 16))
                                        .setAutoEnterEnabled(isCallActive)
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
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && isCallActive) {
            PictureInPictureParams params = new PictureInPictureParams.Builder().setAspectRatio(new Rational(9, 16))
                    .build();
            enterPictureInPictureMode(params);
        }
    }
}