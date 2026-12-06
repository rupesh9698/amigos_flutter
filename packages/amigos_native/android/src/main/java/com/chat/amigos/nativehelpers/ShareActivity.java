package com.chat.amigos.nativehelpers;

import android.app.Activity;
import android.content.ContentResolver;
import android.content.Context;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.OpenableColumns;
import android.webkit.MimeTypeMap;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.List;

/**
 * Receives "Share → Amigos" from other apps (text, links, photos, videos,
 * documents). It copies what was shared into the app's cache (the other
 * app's read grant ends with this activity), leaves a note for the app and
 * brings Amigos to the front, where the user picks the chats, groups or
 * story to send it to. It has no screen of its own.
 */
public class ShareActivity extends Activity {

  static final String PENDING = "pending_share.json";

  /** More than this is cut off: a share sheet is not a backup tool. */
  private static final int MAX_FILES = 30;

  @Override
  protected void onCreate(Bundle savedInstanceState) {
    super.onCreate(savedInstanceState);
    final Intent intent = getIntent();
    final Context app = getApplicationContext();
    new Thread(() -> {
      try {
        JSONObject share = read(app, intent);
        if (share != null) {
          File note = new File(app.getFilesDir(), PENDING);
          try (OutputStream out = new FileOutputStream(note)) {
            out.write(share.toString().getBytes("UTF-8"));
          }
        }
      } catch (Exception ignored) {
        // Nothing usable was shared: just open the app.
      }
      new Handler(Looper.getMainLooper()).post(() -> {
        Intent launch = getPackageManager().getLaunchIntentForPackage(getPackageName());
        if (launch != null) {
          launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK
              | Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED);
          launch.putExtra("amigos_share", true);
          startActivity(launch);
        }
        finish();
        overridePendingTransition(0, 0);
      });
    }).start();
  }

  private static JSONObject read(Context context, Intent intent) throws Exception {
    if (intent == null) return null;
    String action = intent.getAction();
    if (!Intent.ACTION_SEND.equals(action) && !Intent.ACTION_SEND_MULTIPLE.equals(action)) {
      return null;
    }
    List<Uri> uris = new ArrayList<>();
    if (Intent.ACTION_SEND.equals(action)) {
      Uri one = intent.getParcelableExtra(Intent.EXTRA_STREAM);
      if (one != null) uris.add(one);
    } else {
      ArrayList<Uri> many = intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM);
      if (many != null) uris.addAll(many);
    }
    if (uris.isEmpty() && intent.getClipData() != null) {
      for (int i = 0; i < intent.getClipData().getItemCount(); i++) {
        Uri u = intent.getClipData().getItemAt(i).getUri();
        if (u != null) uris.add(u);
      }
    }

    File dir = new File(context.getCacheDir(), "shared");
    // Leftovers of an earlier share that was never sent.
    File[] old = dir.listFiles();
    if (old != null) for (File f : old) f.delete();
    dir.mkdirs();

    JSONArray files = new JSONArray();
    ContentResolver resolver = context.getContentResolver();
    int n = 0;
    for (Uri uri : uris) {
      if (n >= MAX_FILES) break;
      // Never let another app hand us one of our own private files.
      if ("file".equals(uri.getScheme())) continue;
      String mime = resolver.getType(uri);
      if (mime == null) mime = intent.getType();
      String name = displayName(resolver, uri);
      if (name == null || name.isEmpty()) {
        String ext = mime == null ? null
            : MimeTypeMap.getSingleton().getExtensionFromMimeType(mime);
        name = "shared_" + n + (ext == null ? "" : "." + ext);
      }
      name = name.replaceAll("[\\\\/:*?\"<>|]", "_");
      File target = new File(dir, n + "_" + name);
      try (InputStream in = resolver.openInputStream(uri);
           OutputStream out = new FileOutputStream(target)) {
        if (in == null) continue;
        byte[] buf = new byte[64 * 1024];
        int r;
        while ((r = in.read(buf)) != -1) out.write(buf, 0, r);
      } catch (Exception e) {
        target.delete();
        continue;
      }
      JSONObject f = new JSONObject();
      f.put("path", target.getAbsolutePath());
      f.put("name", name);
      f.put("mime", mime == null ? "application/octet-stream" : mime);
      files.put(f);
      n++;
    }

    CharSequence text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT);
    String subject = intent.getStringExtra(Intent.EXTRA_SUBJECT);
    if (files.length() == 0 && (text == null || text.length() == 0)) return null;

    JSONObject share = new JSONObject();
    share.put("files", files);
    if (text != null) share.put("text", text.toString());
    if (subject != null) share.put("subject", subject);
    share.put("at", System.currentTimeMillis());
    return share;
  }

  private static String displayName(ContentResolver resolver, Uri uri) {
    try (Cursor c = resolver.query(uri, new String[] {OpenableColumns.DISPLAY_NAME},
        null, null, null)) {
      if (c != null && c.moveToFirst()) return c.getString(0);
    } catch (Exception ignored) {
    }
    String last = uri.getLastPathSegment();
    return last == null ? null : new File(last).getName();
  }

  /** The waiting share as JSON, removed once taken. */
  static String take(Context context) {
    File note = new File(context.getFilesDir(), PENDING);
    if (!note.exists()) return null;
    try (java.io.FileInputStream in = new java.io.FileInputStream(note)) {
      byte[] data = new byte[(int) note.length()];
      int read = 0;
      while (read < data.length) {
        int r = in.read(data, read, data.length - read);
        if (r < 0) break;
        read += r;
      }
      return new String(data, 0, read, "UTF-8");
    } catch (Exception e) {
      return null;
    } finally {
      note.delete();
    }
  }
}
