package com.gymbuddy.gymbuddy

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BlurMaskFilter
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.RectF
import android.media.ExifInterface
import android.os.Build
import android.os.Handler
import android.os.Looper
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.common.moduleinstall.ModuleInstall
import com.google.android.gms.common.moduleinstall.ModuleInstallRequest
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.common.MlKitException
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.segmentation.subject.SubjectSegmentation
import com.google.mlkit.vision.segmentation.subject.SubjectSegmenter
import com.google.mlkit.vision.segmentation.subject.SubjectSegmenterOptions
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * F1.3 label camera flow (ADDENDUM F2), channel 'gymbuddy/label'. See android/NATIVE_NOTES.md.
 *
 * - recognize({path}): ML Kit text recognition, BUNDLED Latin model (offline, no download).
 *   The photo is decoded upright (EXIF) and at most 2048 px; the answer is in that frame:
 *   {width, height, lines: [{text, points: [x0,y0,..,x3,y3], confidence?, angle}]}.
 * - segmenterStatus(): 'ready' | 'missing' | 'unavailable' (no Google Play services).
 * - requestSegmenter({urgent}): asks Play services for the subject-segmentation model
 *   (deferred = when the phone is idle; urgent = now, only after the user tapped Retry).
 * - cutout({src, dst}): subject cut-out + soft contact shadow + gentle glow on a TRANSPARENT
 *   1024x1024 canvas, written as WebP with alpha to dst. {status: ok|poor|unavailable|failed,
 *   coverage}. The original photo is never modified.
 *
 * Only files inside the app's own data dir are read or written. All work runs on one
 * background thread; ML Kit clients are closed after each call (the phone's RAM is tight).
 */
object LabelChannel {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    fun install(ctx: Context, messenger: BinaryMessenger) {
        val app = ctx.applicationContext
        MethodChannel(messenger, "gymbuddy/label").setMethodCallHandler { call, result ->
            fun reply(block: () -> Any?) {
                worker.execute {
                    try {
                        val v = block()
                        main.post { result.success(v) }
                    } catch (e: Throwable) {
                        main.post { result.error("label", e.message ?: e.javaClass.simpleName, null) }
                    }
                }
            }
            when (call.method) {
                "recognize" -> reply { recognize(app, ownFile(app, call.argument<String>("path"))) }
                "segmenterStatus" -> reply { segmenterStatus(app) }
                "requestSegmenter" -> reply { requestSegmenter(app, call.argument<Boolean>("urgent") == true) }
                "cutout" -> reply {
                    cutout(app, ownFile(app, call.argument<String>("src")), ownFile(app, call.argument<String>("dst")))
                }
                else -> result.notImplemented()
            }
        }
    }

    /** Only our private files (same rule as the gallery channel). */
    private fun ownFile(ctx: Context, path: String?): File {
        val f = File(path ?: throw IllegalArgumentException("path missing"))
        val root = File(ctx.applicationInfo.dataDir).canonicalPath + File.separator
        require(f.canonicalPath.startsWith(root)) { "not an app file" }
        return f
    }

    /** Decodes [f] upright (EXIF orientation applied) with the long edge <= [maxEdge]. */
    private fun decodeUpright(f: File, maxEdge: Int): Bitmap {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(f.path, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) throw IllegalArgumentException("not an image")
        var sample = 1
        while (max(bounds.outWidth, bounds.outHeight) / (sample * 2) >= maxEdge) sample *= 2
        val opts = BitmapFactory.Options().apply {
            inSampleSize = sample
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        var bmp = BitmapFactory.decodeFile(f.path, opts) ?: throw IllegalArgumentException("not an image")
        val m = Matrix()
        val edge = max(bmp.width, bmp.height)
        if (edge > maxEdge) {
            val s = maxEdge.toFloat() / edge
            m.postScale(s, s)
        }
        val orientation = try {
            ExifInterface(f.path).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
        } catch (_: Exception) {
            ExifInterface.ORIENTATION_NORMAL
        }
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> m.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> m.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> m.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> m.postScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> m.postScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> { m.postRotate(90f); m.postScale(-1f, 1f) }
            ExifInterface.ORIENTATION_TRANSVERSE -> { m.postRotate(270f); m.postScale(-1f, 1f) }
        }
        if (!m.isIdentity) {
            val r = Bitmap.createBitmap(bmp, 0, 0, bmp.width, bmp.height, m, true)
            if (r !== bmp) bmp.recycle()
            bmp = r
        }
        return bmp
    }

    // ------------------------------------------------------------------ text

    private fun recognize(ctx: Context, f: File): Map<String, Any?> {
        val bmp = decodeUpright(f, 2048)
        val recognizer = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
        try {
            val text = Tasks.await(recognizer.process(InputImage.fromBitmap(bmp, 0)), 60, TimeUnit.SECONDS)
            val lines = ArrayList<Map<String, Any?>>()
            for (block in text.textBlocks) {
                for (line in block.lines) {
                    val pts = line.cornerPoints ?: continue
                    if (pts.size != 4 || line.text.isBlank()) continue
                    val flat = ArrayList<Int>(8)
                    for (p in pts) { flat.add(p.x); flat.add(p.y) }
                    val conf = line.confidence
                    lines.add(
                        mapOf(
                            "text" to line.text,
                            "points" to flat,
                            // 0 = the engine gave none (older Play services builds).
                            "confidence" to if (conf > 0f) conf.toDouble() else null,
                            "angle" to line.angle.toDouble(),
                        )
                    )
                }
            }
            return mapOf("width" to bmp.width, "height" to bmp.height, "lines" to lines)
        } finally {
            recognizer.close()
            bmp.recycle()
        }
    }

    // ----------------------------------------------------------- segmentation

    private fun playServicesOk(ctx: Context): Boolean = try {
        GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(ctx) == ConnectionResult.SUCCESS
    } catch (_: Exception) {
        false
    }

    private fun newSegmenter(): SubjectSegmenter = SubjectSegmentation.getClient(
        SubjectSegmenterOptions.Builder()
            .enableMultipleSubjects(
                SubjectSegmenterOptions.SubjectResultOptions.Builder().enableSubjectBitmap().build()
            )
            .build()
    )

    private fun segmenterStatus(ctx: Context): String {
        if (!playServicesOk(ctx)) return "unavailable"
        val seg = newSegmenter()
        return try {
            val r = Tasks.await(ModuleInstall.getClient(ctx).areModulesAvailable(seg), 20, TimeUnit.SECONDS)
            if (r.areModulesAvailable()) "ready" else "missing"
        } catch (_: Exception) {
            "unavailable"
        } finally {
            seg.close()
        }
    }

    private fun requestSegmenter(ctx: Context, urgent: Boolean): String {
        if (!playServicesOk(ctx)) return "unavailable"
        val seg = newSegmenter()
        return try {
            val client = ModuleInstall.getClient(ctx)
            if (Tasks.await(client.areModulesAvailable(seg), 20, TimeUnit.SECONDS).areModulesAvailable()) {
                "ready"
            } else {
                if (urgent) {
                    client.installModules(ModuleInstallRequest.newBuilder().addApi(seg).build())
                } else {
                    client.deferredInstall(seg)
                }
                "requested"
            }
        } catch (_: Exception) {
            "unavailable"
        } finally {
            seg.close()
        }
    }

    private fun cutout(ctx: Context, src: File, dst: File): Map<String, Any?> {
        if (!playServicesOk(ctx)) return mapOf("status" to "unavailable")
        val bmp = decodeUpright(src, 1280)
        val seg = newSegmenter()
        try {
            val res = try {
                Tasks.await(seg.process(InputImage.fromBitmap(bmp, 0)), 60, TimeUnit.SECONDS)
            } catch (e: Exception) {
                val c = (e.cause as? MlKitException ?: e as? MlKitException)?.errorCode
                // Model not on the phone yet: ask for it quietly (idle install) and fall back.
                if (c == MlKitException.UNAVAILABLE) {
                    try { ModuleInstall.getClient(ctx).deferredInstall(seg) } catch (_: Exception) {}
                    return mapOf("status" to "unavailable")
                }
                return mapOf("status" to "failed", "reason" to (e.message ?: "segmentation failed"))
            }
            // The product: the biggest subject near the middle (a hand at the edge loses).
            val cx = bmp.width / 2f
            val cy = bmp.height / 2f
            val diag = kotlin.math.hypot(cx, cy)
            val best = res.subjects.filter { it.bitmap != null && it.width > 0 && it.height > 0 }.maxByOrNull {
                val sx = it.startX + it.width / 2f
                val sy = it.startY + it.height / 2f
                val dist = kotlin.math.hypot(sx - cx, sy - cy) / diag
                it.width.toFloat() * it.height * (1.2f - dist)
            } ?: return mapOf("status" to "poor", "coverage" to 0.0)
            val sub = best.bitmap!!
            try {
                val q = maskQuality(sub)
                val coverage = q.first.toDouble() / (bmp.width.toDouble() * bmp.height)
                // Too small, almost the whole photo, or fragmented: not a clean product mask.
                if (coverage < 0.02 || coverage > 0.92 || q.second < 0.30f) {
                    return mapOf("status" to "poor", "coverage" to coverage)
                }
                val out = composite(sub)
                try {
                    dst.parentFile?.mkdirs()
                    val tmp = File(dst.path + ".part")
                    FileOutputStream(tmp).use { os ->
                        @Suppress("DEPRECATION")
                        val fmt = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            Bitmap.CompressFormat.WEBP_LOSSY
                        } else {
                            Bitmap.CompressFormat.WEBP
                        }
                        if (!out.compress(fmt, 88, os)) throw IllegalStateException("WebP encode failed")
                    }
                    if (!tmp.renameTo(dst)) {
                        tmp.copyTo(dst, overwrite = true)
                        tmp.delete()
                    }
                } finally {
                    out.recycle()
                }
                return mapOf("status" to "ok", "coverage" to coverage)
            } finally {
                sub.recycle()
            }
        } finally {
            seg.close()
            bmp.recycle()
        }
    }

    /** (opaque pixel count, solidity = opaque pixels / bounding-box area). */
    private fun maskQuality(sub: Bitmap): Pair<Int, Float> {
        val w = sub.width
        val h = sub.height
        val row = IntArray(w)
        var n = 0
        var l = w; var t = h; var r = -1; var b = -1
        for (y in 0 until h) {
            sub.getPixels(row, 0, w, 0, y, w, 1)
            for (x in 0 until w) {
                if ((row[x] ushr 24) >= 128) {
                    n++
                    if (x < l) l = x
                    if (x > r) r = x
                    if (y < t) t = y
                    if (y > b) b = y
                }
            }
        }
        if (n == 0) return Pair(0, 0f)
        val box = (r - l + 1).toFloat() * (b - t + 1)
        return Pair(n, n / box)
    }

    /** Alpha bounding box (alpha >= 24) as left, top, right(excl), bottom(excl). */
    private fun alphaBounds(sub: Bitmap): IntArray {
        val w = sub.width
        val h = sub.height
        val row = IntArray(w)
        var l = w; var t = h; var r = 0; var b = 0
        for (y in 0 until h) {
            sub.getPixels(row, 0, w, 0, y, w, 1)
            for (x in 0 until w) {
                if ((row[x] ushr 24) >= 24) {
                    if (x < l) l = x
                    if (x + 1 > r) r = x + 1
                    if (y < t) t = y
                    if (y + 1 > b) b = y + 1
                }
            }
        }
        return if (r <= l || b <= t) intArrayOf(0, 0, w, h) else intArrayOf(l, t, r, b)
    }

    /**
     * Transparent 1024x1024: gentle white glow behind the product, a soft contact shadow under
     * it and a faint drop shadow (the F1.0 recomposite, without the server's sweep background,
     * so it sits on light and dark screens alike).
     */
    private fun composite(sub: Bitmap): Bitmap {
        val size = 1024
        val bb = alphaBounds(sub)
        val crop = Bitmap.createBitmap(sub, bb[0], bb[1], bb[2] - bb[0], bb[3] - bb[1])
        val box = size * 0.72f
        val s = min(box / crop.width, box / crop.height)
        val dw = max(1, (crop.width * s).roundToInt())
        val dh = max(1, (crop.height * s).roundToInt())
        val scaled = Bitmap.createScaledBitmap(crop, dw, dh, true)
        if (crop !== sub && crop !== scaled) crop.recycle()
        val left = (size - dw) / 2f
        val bottom = size * 0.86f
        val top = bottom - dh
        val out = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val c = Canvas(out)
        val silhouette = scaled.extractAlpha()
        try {
            // gentle bloom (strong bloom blew out white text in F1.0)
            val glow = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = Color.argb(96, 255, 255, 255)
                maskFilter = BlurMaskFilter(size * 0.05f, BlurMaskFilter.Blur.NORMAL)
            }
            c.drawBitmap(silhouette, left, top, glow)
            // soft contact shadow (an ellipse at the base)
            val contact = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = Color.argb(110, 0, 0, 0)
                maskFilter = BlurMaskFilter(max(6f, dw * 0.06f), BlurMaskFilter.Blur.NORMAL)
            }
            c.drawOval(
                RectF(left + dw * 0.1f, bottom - dh * 0.025f, left + dw * 0.9f, bottom + dh * 0.04f),
                contact,
            )
            // faint drop shadow of the silhouette
            val drop = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = Color.argb(56, 0, 0, 0)
                maskFilter = BlurMaskFilter(size * 0.014f, BlurMaskFilter.Blur.NORMAL)
            }
            c.drawBitmap(silhouette, left + size * 0.006f, top + size * 0.014f, drop)
            c.drawBitmap(scaled, left, top, Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG))
        } finally {
            silhouette.recycle()
            if (scaled !== sub) scaled.recycle()
        }
        return out
    }
}
