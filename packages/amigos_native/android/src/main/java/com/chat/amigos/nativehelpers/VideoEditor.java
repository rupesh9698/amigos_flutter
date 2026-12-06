package com.chat.amigos.nativehelpers;

import android.content.Context;
import android.graphics.Bitmap;
import android.media.MediaMetadataRetriever;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;

import androidx.annotation.NonNull;
import androidx.media3.common.Effect;
import androidx.media3.common.MediaItem;
import androidx.media3.common.MimeTypes;
import androidx.media3.effect.Crop;
import androidx.media3.effect.ScaleAndRotateTransformation;
import androidx.media3.transformer.Composition;
import androidx.media3.transformer.EditedMediaItem;
import androidx.media3.transformer.Effects;
import androidx.media3.transformer.ExportException;
import androidx.media3.transformer.ExportResult;
import androidx.media3.transformer.Transformer;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.util.HashMap;
import java.util.Map;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/**
 * Trims, crops, rotates and mutes a video with Android's Media3 Transformer
 * (hardware H.264 encoding, so it is quick and adds no FFmpeg to the app).
 *
 * Arguments: input, output, startMs, endMs (-1 = to the end), rotate (0, 90,
 * 180, 270 clockwise), crop as left/top/right/bottom fractions of the
 * upright picture (0..1, before rotating) and mute.
 */
final class VideoEditor {
  private VideoEditor() {}

  static void edit(Context context, MethodCall call, MethodChannel.Result result) {
    final String input = call.argument("input");
    final String output = call.argument("output");
    if (input == null || output == null) {
      result.error("args", "input and output are required", null);
      return;
    }
    final long start = number(call.argument("startMs"), 0);
    final long end = number(call.argument("endMs"), -1);
    final int rotate = (int) number(call.argument("rotate"), 0);
    final double left = decimal(call.argument("left"), 0);
    final double top = decimal(call.argument("top"), 0);
    final double right = decimal(call.argument("right"), 1);
    final double bottom = decimal(call.argument("bottom"), 1);
    final boolean mute = Boolean.TRUE.equals(call.argument("mute"));

    // Transformer must be built and started on a thread with a Looper.
    new Handler(Looper.getMainLooper()).post(() -> {
      try {
        MediaItem.ClippingConfiguration.Builder clip =
            new MediaItem.ClippingConfiguration.Builder().setStartPositionMs(Math.max(0, start));
        if (end > start) clip.setEndPositionMs(end);
        MediaItem item = new MediaItem.Builder()
            .setUri(Uri.fromFile(new File(input)))
            .setClippingConfiguration(clip.build())
            .build();

        List<Effect> video = new ArrayList<>();
        boolean cropped = left > 0.001 || top > 0.001 || right < 0.999 || bottom < 0.999;
        if (cropped) {
          // Normalised device coordinates: -1..1, y pointing up.
          video.add(new Crop(
              (float) (left * 2 - 1),
              (float) (right * 2 - 1),
              (float) (1 - bottom * 2),
              (float) (1 - top * 2)));
        }
        int turn = ((rotate % 360) + 360) % 360;
        if (turn != 0) {
          // Media3 turns counter-clockwise.
          video.add(new ScaleAndRotateTransformation.Builder()
              .setRotationDegrees(360 - turn)
              .build());
        }

        EditedMediaItem edited = new EditedMediaItem.Builder(item)
            .setRemoveAudio(mute)
            .setEffects(new Effects(Collections.emptyList(), video))
            .build();

        new File(output).delete();
        Transformer transformer = new Transformer.Builder(context)
            .setVideoMimeType(MimeTypes.VIDEO_H264)
            .addListener(new Transformer.Listener() {
              @Override
              public void onCompleted(@NonNull Composition composition,
                  @NonNull ExportResult exportResult) {
                result.success(output);
              }

              @Override
              public void onError(@NonNull Composition composition,
                  @NonNull ExportResult exportResult,
                  @NonNull ExportException exception) {
                new File(output).delete();
                result.error("export", exception.getMessage(), null);
              }
            })
            .build();
        transformer.start(edited, output);
      } catch (Exception e) {
        result.error("export", e.getMessage(), null);
      }
    });
  }

  /**
   * Video facts and a strip of small frames for the trim bar: width and
   * height as shown (after the file's rotation), duration in ms, and
   * [count] JPEG frames spread over the video, [height] pixels tall.
   */
  static void frames(MethodCall call, MethodChannel.Result result) {
    final String path = call.argument("path");
    final int count = (int) number(call.argument("count"), 8);
    final int height = (int) number(call.argument("height"), 96);
    final Handler main = new Handler(Looper.getMainLooper());
    new Thread(() -> {
      MediaMetadataRetriever r = new MediaMetadataRetriever();
      try {
        r.setDataSource(path);
        long duration = parse(r.extractMetadata(
            MediaMetadataRetriever.METADATA_KEY_DURATION));
        int w = (int) parse(r.extractMetadata(
            MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH));
        int h = (int) parse(r.extractMetadata(
            MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT));
        int rotation = (int) parse(r.extractMetadata(
            MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION));
        if (rotation == 90 || rotation == 270) {
          int t = w; w = h; h = t;
        }
        List<byte[]> frames = new ArrayList<>();
        int frameW = h > 0 ? Math.max(1, height * w / h) : height;
        for (int i = 0; i < count && duration > 0; i++) {
          long at = (duration * 1000L) * (2L * i + 1) / (2L * count);
          Bitmap b = android.os.Build.VERSION.SDK_INT >= 27
              ? r.getScaledFrameAtTime(at, MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
                  frameW, height)
              : r.getFrameAtTime(at, MediaMetadataRetriever.OPTION_CLOSEST_SYNC);
          if (b == null) continue;
          ByteArrayOutputStream out = new ByteArrayOutputStream();
          b.compress(Bitmap.CompressFormat.JPEG, 70, out);
          b.recycle();
          frames.add(out.toByteArray());
        }
        Map<String, Object> map = new HashMap<>();
        map.put("durationMs", duration);
        map.put("width", w);
        map.put("height", h);
        map.put("frames", frames);
        main.post(() -> result.success(map));
      } catch (Exception e) {
        main.post(() -> result.error("frames", e.getMessage(), null));
      } finally {
        try { r.release(); } catch (Exception ignored) {}
      }
    }).start();
  }

  private static long parse(String value) {
    try {
      return value == null ? 0 : Long.parseLong(value.trim());
    } catch (NumberFormatException e) {
      return 0;
    }
  }

  private static long number(Object value, long fallback) {
    return value instanceof Number ? ((Number) value).longValue() : fallback;
  }

  private static double decimal(Object value, double fallback) {
    return value instanceof Number ? ((Number) value).doubleValue() : fallback;
  }
}
