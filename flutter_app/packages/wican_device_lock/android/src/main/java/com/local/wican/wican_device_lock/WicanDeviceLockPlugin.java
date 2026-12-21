// SPDX-License-Identifier: MPL-2.0
package com.local.wican.wican_device_lock;

import android.app.KeyguardManager;
import android.content.Context;

import androidx.annotation.NonNull;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/**
 * isDeviceLocked: true while the phone sits behind a secure lock screen
 * (PIN / pattern / password / biometric). A swipe-only lock screen is not
 * "locked" (KeyguardManager.isDeviceLocked, API 22+).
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
        } else {
            result.notImplemented();
        }
    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        channel.setMethodCallHandler(null);
        channel = null;
        context = null;
    }
}
