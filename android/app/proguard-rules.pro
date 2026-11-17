# R8 rules for the release build (code shrinking is on).
# Flutter's own rules and most plugins' rules are added automatically; these
# cover libraries that look classes up by name (JNI, reflection, Gson).

# This app's own Android code (method channels, widget, call service).
-keep class com.chat.amigos.** { *; }

# Native code calls back into these by name.
-keepclasseswithmembernames class * {
    native <methods>;
}

# WebRTC / LiveKit calls (JNI).
-keep class org.webrtc.** { *; }
-keep class com.cloudwebrtc.webrtc.** { *; }
-keep class io.livekit.** { *; }
-dontwarn org.webrtc.**

# FFmpeg (call recording, media): JNI callbacks.
-keep class com.antonkarpenko.ffmpegkit.** { *; }
-keep class com.arthenica.** { *; }
-dontwarn com.arthenica.**

# Local notifications: scheduled notifications are stored with Gson.
-keep class com.dexterous.** { *; }
-keepattributes Signature
-keepattributes *Annotation*
-keep class * extends com.google.gson.TypeAdapter
-keep class * implements com.google.gson.TypeAdapterFactory
-keep class * implements com.google.gson.JsonSerializer
-keep class * implements com.google.gson.JsonDeserializer
-keep class com.google.gson.reflect.TypeToken { *; }
-keep class * extends com.google.gson.reflect.TypeToken

# ML Kit (sticker cut-outs).
-keep class com.google.mlkit.** { *; }
-dontwarn com.google.mlkit.**

# Home screen widget, video compression.
-keep class es.antonborri.home_widget.** { *; }
-keep class com.example.video_compress.** { *; }
-keep class com.otaliastudios.transcoder.** { *; }

# Crash reports keep file names and line numbers (mapping is uploaded).
-keepattributes SourceFile,LineNumberTable
-keep public class * extends java.lang.Exception

# Flutter's deferred components reference Play Core, which is not used.
-dontwarn com.google.android.play.core.**
