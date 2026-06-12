package com.chat.amigos;

import android.app.PictureInPictureParams;
import android.content.Intent;
import android.os.Build;
import android.util.Rational;

import androidx.annotation.NonNull;

import io.flutter.embedding.android.FlutterActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.MethodChannel;

public class MainActivity extends FlutterActivity {

    private static final String CHANNEL = "amigos/pip";
    public static boolean isCallActive = false;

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
                        case "stopCallService" -> {
                            Intent serviceIntent = new Intent(this, CallForegroundService.class);
                            serviceIntent.setAction(CallForegroundService.ACTION_STOP);
                            startService(serviceIntent);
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
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && isCallActive) {
            PictureInPictureParams params = new PictureInPictureParams.Builder().setAspectRatio(new Rational(9, 16))
                    .build();
            enterPictureInPictureMode(params);
        }
    }
}