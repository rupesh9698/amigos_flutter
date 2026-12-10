package com.chat.amigos.nativehelpers;

import android.content.ClipData;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ResolveInfo;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Color;
import android.graphics.pdf.PdfRenderer;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.os.PowerManager;

import androidx.annotation.NonNull;
import androidx.core.app.Person;
import androidx.core.content.FileProvider;
import androidx.core.content.pm.ShortcutInfoCompat;
import androidx.core.content.pm.ShortcutManagerCompat;
import androidx.core.graphics.drawable.IconCompat;

import java.io.File;
import java.io.FileOutputStream;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/**
 * Android helpers for chat notifications. Registered in every Flutter
 * engine (also the push isolate), so notifications built in the background
 * can use them.
 *
 *  - pushConversation: publishes a long-lived "conversation" shortcut. A
 *    messaging notification linked to it (shortcutId) is shown by Android 11+
 *    as a conversation: the person's photo with a small app badge, in the
 *    Conversations section, like WhatsApp.
 *  - contentUri: a content:// address for a file in cache/notif/, readable by
 *    the system UI, so a photo can be shown inside a message.
 */
public class AmigosNativePlugin implements FlutterPlugin, MethodChannel.MethodCallHandler {
  private static final String CONVERSATION = "android.shortcut.conversation";

  private MethodChannel channel;
  private Context context;

  /** Screen off while the phone is held to the ear (voice calls). */
  private static PowerManager.WakeLock proximity;

  @Override
  public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
    context = binding.getApplicationContext();
    channel = new MethodChannel(binding.getBinaryMessenger(), "amigos/native");
    channel.setMethodCallHandler(this);
  }

  @Override
  public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
    channel.setMethodCallHandler(null);
    channel = null;
  }

  @Override
  public void onMethodCall(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
    try {
      switch (call.method) {
        case "pushConversation":
          result.success(pushConversation(
              call.argument("id"), call.argument("name"), call.argument("icon")));
          break;
        case "removeConversation":
          String id = call.argument("id");
          ShortcutManagerCompat.removeLongLivedShortcuts(
              context, Collections.singletonList(id));
          result.success(true);
          break;
        case "proximity":
          result.success(setProximity(Boolean.TRUE.equals(call.argument("on"))));
          break;
        case "openFile":
          result.success(openFile(call.argument("path"), call.argument("mime")));
          break;
        case "pdfInfo":
          result.success(pdfInfo(call.argument("path")));
          break;
        case "pdfPage":
          Integer index = call.argument("index");
          Integer width = call.argument("width");
          result.success(pdfPage(
              call.argument("path"), call.argument("out"),
              index == null ? 0 : index, width == null ? 1080 : width));
          break;
        case "mediaDir":
          result.success(mediaDir());
          break;
        case "contentUri":
          result.success(contentUri(call.argument("path")));
          break;
        case "editVideo":
          // Answers asynchronously, when the export finishes.
          VideoEditor.edit(context, call, result);
          break;
        case "videoFrames":
          // Answers from a background thread when the frames are ready.
          VideoEditor.frames(call, result);
          break;
        case "takeShare":
          result.success(ShareActivity.take(context));
          break;
        default:
          result.notImplemented();
      }
    } catch (Exception e) {
      result.error("native", e.getMessage(), null);
    }
  }

  private boolean pushConversation(String id, String name, String iconPath) {
    if (id == null || name == null) return false;
    IconCompat icon = null;
    if (iconPath != null) {
      Bitmap bitmap = BitmapFactory.decodeFile(iconPath);
      if (bitmap != null) icon = IconCompat.createWithBitmap(bitmap);
    }
    Person.Builder person = new Person.Builder().setName(name).setKey(id).setImportant(true);
    if (icon != null) person.setIcon(icon);

    Intent intent = context.getPackageManager().getLaunchIntentForPackage(context.getPackageName());
    if (intent == null) intent = new Intent();
    intent.setAction(Intent.ACTION_VIEW);
    intent.putExtra("convId", id);

    ShortcutInfoCompat.Builder builder = new ShortcutInfoCompat.Builder(context, id)
        .setShortLabel(name)
        .setLongLived(true)
        .setPerson(person.build())
        .setIntent(intent)
        .setCategories(Collections.singleton(CONVERSATION));
    if (icon != null) builder.setIcon(icon);
    return ShortcutManagerCompat.pushDynamicShortcut(context, builder.build());
  }

  /**
   * Android/media/<package>: the folder photos and other chat files are kept
   * in. Answered here (not by the activity) so the push isolate, which runs
   * without any activity, saves to the same place.
   */
  private String mediaDir() {
    File[] dirs = context.getExternalMediaDirs();
    File dir = dirs.length > 0 ? dirs[0] : null;
    if (dir != null && !dir.exists()) dir.mkdirs();
    return dir == null ? null : dir.getAbsolutePath();
  }

  private boolean setProximity(boolean on) {
    PowerManager power = (PowerManager) context.getSystemService(Context.POWER_SERVICE);
    if (power == null
        || !power.isWakeLockLevelSupported(PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK)) {
      return false;
    }
    if (on) {
      if (proximity == null) {
        proximity = power.newWakeLock(
            PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK, "amigos:call-proximity");
        proximity.setReferenceCounted(false);
      }
      // Safety cap: released by the app when the call ends anyway.
      if (!proximity.isHeld()) proximity.acquire(4 * 60 * 60 * 1000L);
    } else if (proximity != null && proximity.isHeld()) {
      // Wait for the phone to leave the ear before the screen comes back.
      proximity.release(PowerManager.RELEASE_FLAG_WAIT_FOR_NO_PROXIMITY);
    }
    return true;
  }

  /**
   * Offers the file to the apps that can open it ("Open with"). Returns
   * "done", or "none" when no installed app handles this kind of file.
   */
  private String openFile(String path, String mime) {
    if (path == null) return "none";
    String type = mime == null || mime.isEmpty() ? "*/*" : mime;
    Uri uri = FileProvider.getUriForFile(
        context, context.getPackageName() + ".amigos.notification", new File(path));
    Intent view = new Intent(Intent.ACTION_VIEW);
    view.setDataAndType(uri, type);
    view.setClipData(ClipData.newRawUri("", uri));
    view.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
    List<ResolveInfo> apps = context.getPackageManager().queryIntentActivities(view, 0);
    if (apps.isEmpty()) return "none";
    for (ResolveInfo app : apps) {
      context.grantUriPermission(
          app.activityInfo.packageName, uri, Intent.FLAG_GRANT_READ_URI_PERMISSION);
    }
    Intent chooser = Intent.createChooser(view, null);
    chooser.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_GRANT_READ_URI_PERMISSION);
    context.startActivity(chooser);
    return "done";
  }

  /** Page count and each page's size (points), or null if not readable. */
  private Map<String, Object> pdfInfo(String path) {
    if (path == null) return null;
    try (ParcelFileDescriptor fd = ParcelFileDescriptor.open(
            new File(path), ParcelFileDescriptor.MODE_READ_ONLY);
        PdfRenderer renderer = new PdfRenderer(fd)) {
      List<Integer> widths = new ArrayList<>();
      List<Integer> heights = new ArrayList<>();
      for (int i = 0; i < renderer.getPageCount(); i++) {
        try (PdfRenderer.Page page = renderer.openPage(i)) {
          widths.add(page.getWidth());
          heights.add(page.getHeight());
        }
      }
      Map<String, Object> info = new HashMap<>();
      info.put("pages", renderer.getPageCount());
      info.put("widths", widths);
      info.put("heights", heights);
      return info;
    } catch (Exception e) {
      // Password-protected or damaged.
      return null;
    }
  }

  /** Renders page [index] [width] pixels wide into the PNG [out]. */
  private String pdfPage(String path, String out, int index, int width) {
    if (path == null || out == null) return null;
    try (ParcelFileDescriptor fd = ParcelFileDescriptor.open(
            new File(path), ParcelFileDescriptor.MODE_READ_ONLY);
        PdfRenderer renderer = new PdfRenderer(fd);
        PdfRenderer.Page page = renderer.openPage(index)) {
      int w = Math.max(200, Math.min(width, 2400));
      int h = Math.max(1, (int) ((long) w * page.getHeight() / Math.max(1, page.getWidth())));
      Bitmap bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888);
      bitmap.eraseColor(Color.WHITE);
      page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY);
      File target = new File(out);
      File parent = target.getParentFile();
      if (parent != null) parent.mkdirs();
      try (FileOutputStream stream = new FileOutputStream(target)) {
        bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream);
      }
      bitmap.recycle();
      return out;
    } catch (Exception e) {
      return null;
    }
  }

  private String contentUri(String path) {
    if (path == null) return null;
    Uri uri = FileProvider.getUriForFile(
        context, context.getPackageName() + ".amigos.notification", new File(path));
    context.grantUriPermission(
        "com.android.systemui", uri, Intent.FLAG_GRANT_READ_URI_PERMISSION);
    return uri.toString();
  }
}
