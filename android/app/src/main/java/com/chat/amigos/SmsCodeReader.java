package com.chat.amigos;

import android.app.Activity;
import android.content.BroadcastReceiver;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.os.Build;
import android.os.Bundle;

import androidx.annotation.Nullable;

import com.google.android.gms.auth.api.phone.SmsRetriever;
import com.google.android.gms.common.api.CommonStatusCodes;
import com.google.android.gms.common.api.Status;

import io.flutter.plugin.common.MethodChannel;

/**
 * Reads the sign-in SMS two ways at once:
 *
 *  - SMS Retriever: silent, but only when the SMS ends with the app's
 *    11-character hash. Firebase stopped adding it once the Play listing
 *    got a longer name.
 *  - SMS User Consent: needs no hash; Android asks the user once ("Allow
 *    Amigos to read this message?") and hands over that single SMS.
 *
 * Whichever answers first completes the pending call with the SMS text
 * (null when it timed out, was declined or was cancelled).
 */
final class SmsCodeReader {
  static final int REQUEST = 4711;

  private final Activity activity;
  private MethodChannel.Result pending;
  private BroadcastReceiver receiver;

  SmsCodeReader(Activity activity) {
    this.activity = activity;
  }

  void start(MethodChannel.Result result) {
    finish(null); // a previous wait ends
    pending = result;
    try {
      SmsRetriever.getClient(activity).startSmsRetriever();
      SmsRetriever.getClient(activity).startSmsUserConsent(null);
    } catch (Exception e) {
      finish(null);
      return;
    }
    receiver = new BroadcastReceiver() {
      @Override
      public void onReceive(Context context, Intent intent) {
        if (!SmsRetriever.SMS_RETRIEVED_ACTION.equals(intent.getAction())) return;
        Bundle extras = intent.getExtras();
        if (extras == null) return;
        Status status = (Status) extras.get(SmsRetriever.EXTRA_STATUS);
        if (status == null) return;
        if (status.getStatusCode() == CommonStatusCodes.TIMEOUT) {
          finish(null);
          return;
        }
        if (status.getStatusCode() != CommonStatusCodes.SUCCESS) return;
        // Retriever: the message itself.
        String message = extras.getString(SmsRetriever.EXTRA_SMS_MESSAGE);
        if (message != null) {
          finish(message);
          return;
        }
        // User consent: ask first.
        Intent consent = extras.getParcelable(SmsRetriever.EXTRA_CONSENT_INTENT);
        if (consent == null) return;
        // Only ever start Google Play services' own consent screen.
        ComponentName target = consent.resolveActivity(activity.getPackageManager());
        if (target == null || !"com.google.android.gms".equals(target.getPackageName())) {
          return;
        }
        consent.setFlags(consent.getFlags()
            & ~Intent.FLAG_GRANT_READ_URI_PERMISSION
            & ~Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            & ~Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
            & ~Intent.FLAG_GRANT_PREFIX_URI_PERMISSION);
        try {
          activity.startActivityForResult(consent, REQUEST);
        } catch (Exception ignored) {
          // No screen to show it on; the user can still type the code.
        }
      }
    };
    IntentFilter filter = new IntentFilter(SmsRetriever.SMS_RETRIEVED_ACTION);
    if (Build.VERSION.SDK_INT >= 33) {
      activity.registerReceiver(receiver, filter, SmsRetriever.SEND_PERMISSION, null,
          Context.RECEIVER_EXPORTED);
    } else {
      activity.registerReceiver(receiver, filter, SmsRetriever.SEND_PERMISSION, null);
    }
  }

  /** From MainActivity.onActivityResult. */
  boolean onActivityResult(int requestCode, int resultCode, @Nullable Intent data) {
    if (requestCode != REQUEST) return false;
    String message = resultCode == Activity.RESULT_OK && data != null
        ? data.getStringExtra(SmsRetriever.EXTRA_SMS_MESSAGE)
        : null;
    finish(message);
    return true;
  }

  void finish(@Nullable String message) {
    if (receiver != null) {
      try {
        activity.unregisterReceiver(receiver);
      } catch (Exception ignored) {
      }
      receiver = null;
    }
    MethodChannel.Result r = pending;
    pending = null;
    if (r != null) r.success(message);
  }
}
