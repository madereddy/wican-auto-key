// SPDX-License-Identifier: MPL-2.0
package com.local.wican.wican_device_lock;

import android.Manifest;
import android.app.KeyguardManager;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.os.Build;

import androidx.annotation.NonNull;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/**
 * isDeviceLocked: true while the phone sits behind a secure lock screen
 * (PIN / pattern / password / biometric). A swipe-only lock screen is not
 * "locked" (KeyguardManager.isDeviceLocked, API 22+).
 *
 * showBatteryWarning(id, title, text): posts the walk-up guard's low-12 V
 * warning as its own notification (channel "wican_battery"), so it never
 * replaces the guard's foreground notification and its Lock me in button.
 * Answers false when notifications are not allowed (Android 13+ permission).
 */
public class WicanDeviceLockPlugin implements FlutterPlugin, MethodChannel.MethodCallHandler {
    private MethodChannel channel;
    private Context context;

    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
        context = binding.getApplicationContext();
        channel = new MethodChannel(binding.getBinaryMessenger(), "wican_device_lock");
        channel.setMethodCallHandler(this);
    }

    @Override
    public void onMethodCall(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        if ("isDeviceLocked".equals(call.method)) {
            KeyguardManager km = (KeyguardManager) context.getSystemService(Context.KEYGUARD_SERVICE);
            if (km == null) {
                result.error("unavailable", "No KeyguardManager", null);
                return;
            }
            result.success(km.isDeviceLocked());
        } else if ("sdkInt".equals(call.method)) {
            result.success(Build.VERSION.SDK_INT);
        } else if ("showBatteryWarning".equals(call.method)) {
            Integer id = call.argument("id");
            String title = call.argument("title");
            String text = call.argument("text");
            if (id == null || title == null || text == null) {
                result.error("bad_args", "id, title and text are required", null);
                return;
            }
            result.success(showBatteryWarning(id, title, text));
        } else {
            result.notImplemented();
        }
    }

    private static final String CHANNEL_ID = "wican_battery";

    private boolean showBatteryWarning(int id, String title, String text) {
        if (Build.VERSION.SDK_INT >= 33
                && context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)
                        != PackageManager.PERMISSION_GRANTED) {
            return false;
        }
        NotificationManager nm = (NotificationManager) context.getSystemService(Context.NOTIFICATION_SERVICE);
        if (nm == null) return false;
        Notification.Builder b;
        if (Build.VERSION.SDK_INT >= 26) {
            NotificationChannel ch = new NotificationChannel(
                    CHANNEL_ID, "12 V battery", NotificationManager.IMPORTANCE_DEFAULT);
            ch.setDescription("Warns when a car's 12 V battery is low or draining while parked.");
            nm.createNotificationChannel(ch);
            b = new Notification.Builder(context, CHANNEL_ID);
        } else {
            b = new Notification.Builder(context);
        }
        // The app's status-bar silhouette (ic_stat_wican, tools/gen_app_icons.py);
        // the full-colour launcher icon would show as a white blob.
        int icon = context.getResources().getIdentifier(
                "ic_stat_wican", "drawable", context.getPackageName());
        if (icon == 0) icon = context.getApplicationInfo().icon;
        b.setColor(0xFF3E9BFF); // AppColors.link
        b.setSmallIcon(icon != 0 ? icon : android.R.drawable.stat_sys_warning)
                .setContentTitle(title)
                .setContentText(text)
                .setStyle(new Notification.BigTextStyle().bigText(text))
                .setAutoCancel(true)
                .setOnlyAlertOnce(true);
        Intent launch = context.getPackageManager().getLaunchIntentForPackage(context.getPackageName());
        if (launch != null) {
            launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
            b.setContentIntent(PendingIntent.getActivity(
                    context, id, launch, PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT));
        }
        nm.notify(id, b.build());
        return true;
    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        channel.setMethodCallHandler(null);
        channel = null;
        context = null;
    }
}
