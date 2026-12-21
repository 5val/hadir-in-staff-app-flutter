package com.hadirin.staff

import android.app.Activity
import android.content.Intent
import android.content.IntentSender
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import android.os.SystemClock
import android.provider.Settings
import com.google.android.gms.common.api.ResolvableApiException
import com.google.android.gms.location.LocationRequest
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.LocationSettingsRequest
import com.google.android.gms.location.Priority
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.FileOutputStream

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

        // Sprint 7 (absen offline): jam monotonik + boot count, dan kompres foto.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CLOCK_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // Jam monotonik (termasuk saat HP tidur), tidak terpengaruh ubah jam.
                    "elapsedRealtime" -> result.success(SystemClock.elapsedRealtime())
                    // Naik 1 tiap HP restart. null bila tidak terbaca.
                    "bootCount" -> result.success(readBootCount())
                    "compressJpeg" -> {
                        val path = call.argument<String>("path")
                        val out = call.argument<String>("out")
                        val maxSide = call.argument<Int>("maxSide") ?: 720
                        val quality = call.argument<Int>("quality") ?: 75
                        if (path == null || out == null) {
                            result.error("bad_args", "path/out wajib", null)
                        } else {
                            // Dekode bisa lambat di HP murah: jangan di thread UI.
                            Thread {
                                val ok = compressJpeg(path, out, maxSide, quality)
                                runOnUiThread { result.success(ok) }
                            }.start()
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun readBootCount(): Int? {
        return try {
            Settings.Global.getInt(contentResolver, Settings.Global.BOOT_COUNT)
        } catch (t: Throwable) {
            null
        }
    }

    /**
     * Perkecil foto: sisi terpanjang <= maxSide, JPEG kualitas [quality], putar
     * sesuai EXIF (hasil tanpa EXIF). Mengembalikan true bila berhasil.
     */
    private fun compressJpeg(path: String, out: String, maxSide: Int, quality: Int): Boolean {
        var bitmap: Bitmap? = null
        var rotated: Bitmap? = null
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(path, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return false
            var sample = 1
            while ((bounds.outWidth / (sample * 2)) >= maxSide || (bounds.outHeight / (sample * 2)) >= maxSide) {
                sample *= 2
            }
            val opts = BitmapFactory.Options().apply {
                inSampleSize = sample
            }
            bitmap = BitmapFactory.decodeFile(path, opts) ?: return false
            val degrees = when (ExifInterface(path).getAttributeInt(
                ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)) {
                ExifInterface.ORIENTATION_ROTATE_90 -> 90f
                ExifInterface.ORIENTATION_ROTATE_180 -> 180f
                ExifInterface.ORIENTATION_ROTATE_270 -> 270f
                else -> 0f
            }
            val longSide = maxOf(bitmap.width, bitmap.height)
            val scale = if (longSide > maxSide) maxSide.toFloat() / longSide else 1f
            val m = Matrix()
            if (scale < 1f) m.postScale(scale, scale)
            if (degrees != 0f) m.postRotate(degrees)
            rotated = if (scale < 1f || degrees != 0f) {
                Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, m, true)
            } else bitmap
            FileOutputStream(out).use { rotated.compress(Bitmap.CompressFormat.JPEG, quality, it) }
            true
        } catch (t: Throwable) {
            false
        } finally {
            if (rotated != null && rotated !== bitmap) rotated.recycle()
            bitmap?.recycle()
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
        private const val CLOCK_CHANNEL = "com.hadirin.staff/clock"
        private const val REQUEST_ENABLE_LOCATION = 4711
    }
}
