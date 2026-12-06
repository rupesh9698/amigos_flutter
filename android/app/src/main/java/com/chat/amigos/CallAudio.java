package com.chat.amigos;

import android.content.Context;
import android.media.AudioDeviceCallback;
import android.media.AudioDeviceInfo;
import android.media.AudioManager;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * Where a call's sound goes: earpiece, speaker, wired headphones or a
 * Bluetooth headset (by its own name, e.g. "Galaxy Buds2").
 *
 * WebRTC's own audio switch only notices Bluetooth in some situations (it
 * must have had the "Nearby devices" permission when it was made), so the
 * call screen lists and picks outputs through here instead.
 *
 * Ids: "earpiece", "speaker", "bt:<id>", "wired:<id>" (the id is Android's
 * AudioDeviceInfo id, stable while the device stays connected).
 */
final class CallAudio {
    private static final String TAG = "CallAudio";
    private static AudioDeviceCallback callback;

    private CallAudio() {}

    private static AudioManager audio(Context c) {
        return (AudioManager) c.getApplicationContext().getSystemService(Context.AUDIO_SERVICE);
    }

    private static String kindOf(int type) {
        switch (type) {
            case AudioDeviceInfo.TYPE_BUILTIN_EARPIECE:
                return "earpiece";
            case AudioDeviceInfo.TYPE_BUILTIN_SPEAKER:
                return "speaker";
            case AudioDeviceInfo.TYPE_WIRED_HEADSET:
            case AudioDeviceInfo.TYPE_WIRED_HEADPHONES:
            case AudioDeviceInfo.TYPE_USB_HEADSET:
                return "wired";
            case AudioDeviceInfo.TYPE_BLUETOOTH_SCO:
            case 26: // TYPE_BLE_HEADSET
            case 27: // TYPE_BLE_SPEAKER
            case AudioDeviceInfo.TYPE_HEARING_AID:
                return "bt";
            default:
                return null;
        }
    }

    private static String idOf(AudioDeviceInfo d, String kind) {
        if (kind.equals("earpiece") || kind.equals("speaker")) return kind;
        return kind + ":" + d.getId();
    }

    private static String nameOf(AudioDeviceInfo d, String kind) {
        CharSequence n = d.getProductName();
        String name = n == null ? "" : n.toString().trim();
        // The phone's own model name is not a useful label for its speaker.
        if (kind.equals("earpiece") || kind.equals("speaker")) return "";
        if (name.equalsIgnoreCase(Build.MODEL)) return "";
        return name;
    }

    private static List<AudioDeviceInfo> candidates(AudioManager am) {
        List<AudioDeviceInfo> out = new ArrayList<>();
        if (Build.VERSION.SDK_INT >= 31) {
            out.addAll(am.getAvailableCommunicationDevices());
        } else {
            for (AudioDeviceInfo d : am.getDevices(AudioManager.GET_DEVICES_OUTPUTS)) out.add(d);
        }
        return out;
    }

    /** {outputs: [{id, kind, name}], current: id}. */
    static Map<String, Object> list(Context context) {
        AudioManager am = audio(context);
        List<Map<String, Object>> outputs = new ArrayList<>();
        Set<String> seen = new HashSet<>();
        String current = null;
        if (am != null) {
            AudioDeviceInfo active = null;
            if (Build.VERSION.SDK_INT >= 31) active = am.getCommunicationDevice();
            for (AudioDeviceInfo d : candidates(am)) {
                String kind = kindOf(d.getType());
                if (kind == null) continue;
                String name = nameOf(d, kind);
                // One headset can show up twice (classic and LE audio).
                String key = kind + "|" + (kind.equals("bt") || kind.equals("wired") ? name : "");
                if (!seen.add(key)) continue;
                String id = idOf(d, kind);
                Map<String, Object> m = new HashMap<>();
                m.put("id", id);
                m.put("kind", kind);
                m.put("name", name);
                outputs.add(m);
                if (active != null && active.getId() == d.getId()) current = id;
            }
            if (current == null && Build.VERSION.SDK_INT < 31) current = legacyCurrent(am, outputs);
        }
        Map<String, Object> result = new HashMap<>();
        result.put("outputs", outputs);
        result.put("current", current);
        return result;
    }

    @SuppressWarnings("deprecation")
    private static String legacyCurrent(AudioManager am, List<Map<String, Object>> outputs) {
        String wanted = am.isBluetoothScoOn() ? "bt" : am.isSpeakerphoneOn() ? "speaker" : null;
        if (wanted == null) {
            for (Map<String, Object> m : outputs) {
                if ("wired".equals(m.get("kind"))) return (String) m.get("id");
            }
            wanted = "earpiece";
        }
        for (Map<String, Object> m : outputs) {
            if (wanted.equals(m.get("kind"))) return (String) m.get("id");
        }
        return null;
    }

    /** Sends the call's sound to [id]. False if that output is gone. */
    @SuppressWarnings("deprecation")
    static boolean select(Context context, String id) {
        AudioManager am = audio(context);
        if (am == null || id == null) return false;
        try {
            if (Build.VERSION.SDK_INT >= 31) {
                for (AudioDeviceInfo d : am.getAvailableCommunicationDevices()) {
                    String kind = kindOf(d.getType());
                    if (kind != null && idOf(d, kind).equals(id)) {
                        return am.setCommunicationDevice(d);
                    }
                }
                // Same kind, different id (reconnected): take that one.
                String kind = id.contains(":") ? id.substring(0, id.indexOf(':')) : id;
                for (AudioDeviceInfo d : am.getAvailableCommunicationDevices()) {
                    if (kind.equals(kindOf(d.getType()))) return am.setCommunicationDevice(d);
                }
                return false;
            }
            if (id.startsWith("bt")) {
                am.setSpeakerphoneOn(false);
                am.startBluetoothSco();
                am.setBluetoothScoOn(true);
            } else {
                if (am.isBluetoothScoOn()) {
                    am.setBluetoothScoOn(false);
                    am.stopBluetoothSco();
                }
                am.setSpeakerphoneOn(id.equals("speaker"));
            }
            return true;
        } catch (Exception e) {
            Log.w(TAG, "could not select " + id, e);
            return false;
        }
    }

    /** The call is over: Android picks outputs by itself again. */
    @SuppressWarnings("deprecation")
    static void reset(Context context) {
        AudioManager am = audio(context);
        if (am == null) return;
        try {
            if (Build.VERSION.SDK_INT >= 31) {
                am.clearCommunicationDevice();
            } else if (am.isBluetoothScoOn()) {
                am.setBluetoothScoOn(false);
                am.stopBluetoothSco();
            }
        } catch (Exception ignored) {
        }
    }

    /** Calls [onChange] whenever a headset connects or goes away. */
    static void watch(Context context, Runnable onChange) {
        AudioManager am = audio(context);
        if (am == null) return;
        unwatch(context);
        callback = new AudioDeviceCallback() {
            @Override
            public void onAudioDevicesAdded(AudioDeviceInfo[] added) {
                onChange.run();
            }

            @Override
            public void onAudioDevicesRemoved(AudioDeviceInfo[] removed) {
                onChange.run();
            }
        };
        am.registerAudioDeviceCallback(callback, new Handler(Looper.getMainLooper()));
    }

    static void unwatch(Context context) {
        AudioManager am = audio(context);
        if (am != null && callback != null) am.unregisterAudioDeviceCallback(callback);
        callback = null;
    }
}
