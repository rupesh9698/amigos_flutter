package com.chat.amigos;

import android.Manifest;
import android.content.Context;
import android.content.pm.PackageManager;
import android.os.Build;
import android.util.Log;

import java.lang.reflect.Field;

/**
 * WebRTC's audio switcher (flutter_webrtc → AudioSwitch) is created once per
 * app run. If the "Nearby devices" (BLUETOOTH_CONNECT) permission was not
 * granted at that moment, it never watches Bluetooth headsets, so they do
 * not show up in a call until the app is restarted.
 *
 * Once the permission is granted, this throws that switcher away; WebRTC
 * builds a new one (which now sees Bluetooth) the next time it is needed.
 * Uses reflection because the plugin keeps the switcher private; any
 * failure just leaves things as they were.
 */
final class BluetoothAudioFix {
    private static final String TAG = "BluetoothAudioFix";
    private static boolean resetOnce = false;

    private BluetoothAudioFix() {}

    /** True if the switcher was rebuilt. Call on the main thread. */
    static boolean refresh(Context context) {
        if (Build.VERSION.SDK_INT >= 31
                && context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT)
                        != PackageManager.PERMISSION_GRANTED) {
            return false;
        }
        try {
            Class<?> managerClass =
                    Class.forName("com.cloudwebrtc.webrtc.audio.AudioSwitchManager");
            Object manager = managerClass.getField("instance").get(null);
            if (manager == null) return false;
            Field switchField = managerClass.getDeclaredField("audioSwitch");
            switchField.setAccessible(true);
            Object audioSwitch = switchField.get(manager);
            // Not made yet: it will be made with the permission in place.
            if (audioSwitch == null) return false;

            Field bluetooth = findField(audioSwitch.getClass(), "bluetoothHeadsetManager");
            if (bluetooth != null) {
                bluetooth.setAccessible(true);
                if (bluetooth.get(audioSwitch) != null) return false; // already sees Bluetooth
            } else if (resetOnce) {
                return false; // cannot tell: rebuild at most once
            }
            resetOnce = true;

            Field activeField = managerClass.getDeclaredField("isActive");
            activeField.setAccessible(true);
            boolean wasActive = activeField.getBoolean(manager);
            audioSwitch.getClass().getMethod("stop").invoke(audioSwitch);
            switchField.set(manager, null);
            activeField.setBoolean(manager, false);
            if (wasActive) managerClass.getMethod("start").invoke(manager);
            Log.i(TAG, "audio switch rebuilt for Bluetooth");
            return true;
        } catch (Throwable t) {
            Log.w(TAG, "could not rebuild audio switch", t);
            return false;
        }
    }

    private static Field findField(Class<?> type, String name) {
        for (Class<?> c = type; c != null; c = c.getSuperclass()) {
            try {
                return c.getDeclaredField(name);
            } catch (NoSuchFieldException ignored) {
            }
        }
        return null;
    }
}
