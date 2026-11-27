package com.hadirin.staff

import android.app.Activity
import android.content.Intent
import android.content.IntentSender
import com.google.android.gms.common.api.ResolvableApiException
import com.google.android.gms.location.LocationRequest
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.LocationSettingsRequest
import com.google.android.gms.location.Priority
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * B6b: satu channel kecil untuk dialog sistem "Aktifkan lokasi" (Google Play
 * Services SettingsClient). Hasil ke Dart: "enabled" | "denied" | "unavailable"
 * (tanpa Play Services / error; Dart lalu membuka Pengaturan Lokasi).
 */
class MainActivity : FlutterActivity() {
    private var pendingResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "requestEnableLocation" -> requestEnableLocation(result)
                    else -> result.notImplemented()
                }
            }
    }

    private fun requestEnableLocation(result: MethodChannel.Result) {
        if (pendingResult != null) {
            result.success("denied")
            return
        }
        try {
            val request = LocationRequest.Builder(Priority.PRIORITY_HIGH_ACCURACY, 10_000L).build()
            val settings = LocationSettingsRequest.Builder()
                .addLocationRequest(request)
                .setAlwaysShow(true)
                .build()
            LocationServices.getSettingsClient(this)
                .checkLocationSettings(settings)
                .addOnSuccessListener { result.success("enabled") }
                .addOnFailureListener { e ->
                    if (e is ResolvableApiException) {
                        try {
                            pendingResult = result
                            e.startResolutionForResult(this, REQUEST_ENABLE_LOCATION)
                        } catch (ex: IntentSender.SendIntentException) {
                            pendingResult = null
                            result.success("unavailable")
                        }
                    } else {
                        result.success("unavailable")
                    }
                }
        } catch (t: Throwable) {
            pendingResult = null
            result.success("unavailable")
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQUEST_ENABLE_LOCATION) {
            pendingResult?.success(if (resultCode == Activity.RESULT_OK) "enabled" else "denied")
            pendingResult = null
            return
        }
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }

    companion object {
        private const val CHANNEL = "com.hadirin.staff/location"
        private const val REQUEST_ENABLE_LOCATION = 4711
    }
}
