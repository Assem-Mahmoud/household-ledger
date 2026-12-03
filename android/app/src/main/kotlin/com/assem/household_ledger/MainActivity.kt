package com.assem.household_ledger

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Context
import android.content.Intent
import java.io.File
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.Base64
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Bridge between the Flutter UI and Android:
 * permissions, reading the SMS inbox, notifications and the daily reminder.
 */
class MainActivity : FlutterActivity() {

    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingPickResult: MethodChannel.Result? = null
    private var pendingCreateResult: MethodChannel.Result? = null
    private var pendingReceiptResult: MethodChannel.Result? = null
    private var receiptPhoto: File? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "ledger/native")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "permissionStatus" -> result.success(status())

                    "requestPermissions" -> {
                        val wantSms = call.argument<Boolean>("sms") ?: true
                        val missing = mutableListOf<String>()
                        if (wantSms) {
                            if (!has(Manifest.permission.READ_SMS)) missing.add(Manifest.permission.READ_SMS)
                            if (!has(Manifest.permission.RECEIVE_SMS)) missing.add(Manifest.permission.RECEIVE_SMS)
                        }
                        if (Build.VERSION.SDK_INT >= 33 && !has(POST_NOTIFICATIONS)) {
                            missing.add(POST_NOTIFICATIONS)
                        }
                        if (Build.VERSION.SDK_INT >= 23 && missing.isNotEmpty()) {
                            pendingPermissionResult?.success(status())
                            pendingPermissionResult = result
                            requestPermissions(missing.toTypedArray(), PERMISSION_REQUEST)
                        } else {
                            result.success(status())
                        }
                    }

                    "readSms" -> {
                        val since = (call.argument<Number>("since") ?: 0).toLong()
                        val until = (call.argument<Number>("until") ?: Long.MAX_VALUE).toLong()
                        Thread {
                            try {
                                val list = readInbox(since, until)
                                runOnUiThread { result.success(list) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("sms_read_failed", e.message, null) }
                            }
                        }.start()
                    }

                    "notify" -> {
                        Notifier.show(
                            this,
                            call.argument<Int>("id") ?: 1,
                            call.argument<String>("title") ?: "",
                            call.argument<String>("body") ?: ""
                        )
                        result.success(null)
                    }

                    "scheduleReminder" -> {
                        Reminder.save(
                            this,
                            call.argument<Int>("hour") ?: 21,
                            call.argument<Int>("minute") ?: 0,
                            true
                        )
                        Reminder.schedule(this)
                        result.success(null)
                    }

                    "cancelReminder" -> {
                        Reminder.disable(this)
                        result.success(null)
                    }

                    "biometricAvailable" -> {
                        val ok = when {
                            Build.VERSION.SDK_INT >= 30 -> (getSystemService(android.hardware.biometrics.BiometricManager::class.java))
                                .canAuthenticate(android.hardware.biometrics.BiometricManager.Authenticators.BIOMETRIC_WEAK) ==
                                android.hardware.biometrics.BiometricManager.BIOMETRIC_SUCCESS
                            Build.VERSION.SDK_INT == 29 -> @Suppress("DEPRECATION") (getSystemService(android.hardware.biometrics.BiometricManager::class.java))
                                .canAuthenticate() == android.hardware.biometrics.BiometricManager.BIOMETRIC_SUCCESS
                            Build.VERSION.SDK_INT == 28 -> packageManager.hasSystemFeature(PackageManager.FEATURE_FINGERPRINT)
                            else -> false
                        }
                        result.success(ok)
                    }

                    "authenticate" -> {
                        if (Build.VERSION.SDK_INT < 28) { result.success(false); return@setMethodCallHandler }
                        var replied = false
                        fun reply(v: Boolean) { if (!replied) { replied = true; result.success(v) } }
                        try {
                            val prompt = android.hardware.biometrics.BiometricPrompt.Builder(this)
                                .setTitle(call.argument<String>("title") ?: "")
                                .setSubtitle(call.argument<String>("subtitle") ?: "")
                                .setNegativeButton(call.argument<String>("cancel") ?: "Cancel", mainExecutor) { _, _ -> reply(false) }
                                .build()
                            prompt.authenticate(android.os.CancellationSignal(), mainExecutor,
                                object : android.hardware.biometrics.BiometricPrompt.AuthenticationCallback() {
                                    override fun onAuthenticationSucceeded(r: android.hardware.biometrics.BiometricPrompt.AuthenticationResult?) = reply(true)
                                    override fun onAuthenticationError(code: Int, msg: CharSequence?) = reply(false)
                                })
                        } catch (e: Exception) { reply(false) }
                    }

                    "playIntro" -> {
                        // the short opening sound; plays on the media stream, so it is heard even in silent mode
                        try {
                            val mp = android.media.MediaPlayer()
                            mp.setAudioAttributes(
                                android.media.AudioAttributes.Builder()
                                    .setUsage(android.media.AudioAttributes.USAGE_MEDIA)
                                    .setContentType(android.media.AudioAttributes.CONTENT_TYPE_MUSIC)
                                    .build()
                            )
                            val afd = resources.openRawResourceFd(R.raw.shahri_intro)
                            mp.setDataSource(afd.fileDescriptor, afd.startOffset, afd.length)
                            afd.close()
                            mp.setOnCompletionListener { it.release() }
                            mp.setOnPreparedListener { it.start() }
                            mp.prepareAsync()
                        } catch (e: Exception) { }
                        result.success(null)
                    }

                    "setLang" -> {
                        getSharedPreferences(Reminder.PREFS, Context.MODE_PRIVATE)
                            .edit().putString("lang", call.argument<String>("lang") ?: "en").apply()
                        result.success(null)
                    }

                    "setPref" -> {
                        val key = call.argument<String>("key") ?: ""
                        val edit = getSharedPreferences(Reminder.PREFS, Context.MODE_PRIVATE).edit()
                        when (val value = call.argument<Any>("value")) {
                            is Boolean -> edit.putBoolean(key, value)
                            else -> edit.putString(key, value?.toString() ?: "")
                        }
                        edit.apply()
                        result.success(null)
                    }

                    "emailFile" -> {
                        try {
                            result.success(
                                emailFile(
                                    call.argument<String>("content") ?: "",
                                    call.argument<String>("fileName") ?: "backup.json",
                                    call.argument<String>("to") ?: "",
                                    call.argument<String>("subject") ?: "",
                                    call.argument<String>("body") ?: ""
                                )
                            )
                        } catch (e: Exception) {
                            result.error("email_failed", e.message, null)
                        }
                    }

                    // Let the user choose where the automatic backup lives (Google Drive, a folder…).
                    "createBackupFile" -> {
                        pendingCreateResult?.success(null)
                        pendingCreateResult = result
                        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "application/json"
                            putExtra(Intent.EXTRA_TITLE, call.argument<String>("name") ?: "shahri-backup.json")
                        }
                        try {
                            startActivityForResult(intent, CREATE_REQUEST)
                        } catch (e: ActivityNotFoundException) {
                            pendingCreateResult = null
                            result.error("no_picker", "No file picker available", null)
                        }
                    }

                    // Overwrite the chosen backup file (permission kept across restarts).
                    "writeUri" -> {
                        val uri = Uri.parse(call.argument<String>("uri") ?: "")
                        val bytes = (call.argument<String>("content") ?: "").toByteArray(Charsets.UTF_8)
                        Thread {
                            try {
                                val stream = try {
                                    contentResolver.openOutputStream(uri, "wt")
                                } catch (e: Exception) {
                                    contentResolver.openOutputStream(uri, "w")
                                }
                                val out = stream ?: throw IllegalStateException("cannot open")
                                out.use { it.write(bytes) }
                                runOnUiThread { result.success(true) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("write_failed", e.message, null) }
                            }
                        }.start()
                    }

                    "uriLabel" -> {
                        val uri = Uri.parse(call.argument<String>("uri") ?: "")
                        var name = ""
                        try {
                            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                                if (it.moveToFirst()) name = it.getString(0) ?: ""
                            }
                        } catch (e: Exception) {
                        }
                        val where = when {
                            (uri.authority ?: "").contains("com.google.android.apps.docs") -> "Google Drive"
                            (uri.authority ?: "").contains("onedrive") -> "OneDrive"
                            (uri.authority ?: "").contains("externalstorage") -> "Phone storage"
                            (uri.authority ?: "").contains("downloads") -> "Downloads"
                            else -> uri.authority ?: ""
                        }
                        result.success(mapOf("name" to name, "where" to where))
                    }

                    // Share sheet: WhatsApp, email, Drive, Files…
                    "shareFile" -> {
                        try {
                            result.success(
                                emailFile(
                                    call.argument<String>("content") ?: "",
                                    call.argument<String>("fileName") ?: "backup.json",
                                    "",
                                    call.argument<String>("subject") ?: "",
                                    call.argument<String>("body") ?: "",
                                    chooser = true
                                )
                            )
                        } catch (e: Exception) {
                            result.error("share_failed", e.message, null)
                        }
                    }

                    // Receipt scanning: a photo from the camera app, or an image / PDF the user picks.
                    "captureReceipt" -> {
                        pendingReceiptResult?.success(null)
                        pendingReceiptResult = result
                        val dir = ReceiptProvider.dir(this)
                        dir.listFiles()?.forEach { it.delete() }
                        val name = "receipt-${System.currentTimeMillis()}.jpg"
                        receiptPhoto = File(dir, name)
                        val uri = ReceiptProvider.uriFor(name)
                        val intent = Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                            putExtra(MediaStore.EXTRA_OUTPUT, uri)
                            clipData = ClipData.newRawUri(name, uri)
                            addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        try {
                            startActivityForResult(intent, CAMERA_REQUEST)
                        } catch (e: ActivityNotFoundException) {
                            pendingReceiptResult = null
                            result.error("no_camera", "No camera app", null)
                        }
                    }

                    "pickReceipt" -> {
                        pendingReceiptResult?.success(null)
                        pendingReceiptResult = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                            putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("image/*", "application/pdf"))
                        }
                        try {
                            startActivityForResult(intent, RECEIPT_PICK_REQUEST)
                        } catch (e: ActivityNotFoundException) {
                            pendingReceiptResult = null
                            result.error("no_picker", "No file picker available", null)
                        }
                    }

                    // Package name and signing-certificate SHA-1, sent with AI requests (API key restrictions).
                    "appSignature" -> result.success(mapOf("package" to packageName, "sha1" to signingSha1()))

                    "installedFromPlay" -> {
                        val installer = try {
                            if (Build.VERSION.SDK_INT >= 30) packageManager.getInstallSourceInfo(packageName).installingPackageName
                            else @Suppress("DEPRECATION") packageManager.getInstallerPackageName(packageName)
                        } catch (e: Exception) { null }
                        result.success(installer == "com.android.vending")
                    }

                    // App Check debug secret of this phone (Firebase keeps it in its own preferences).
                    "appCheckToken" -> {
                        val prefs = appCheckPrefs(call.argument<String>("appId") ?: "")
                        result.success(prefs.getString(APPCHECK_SECRET_KEY, null))
                    }

                    // Use one registered tester secret on every phone (set before App Check starts).
                    "seedAppCheckToken" -> {
                        val token = call.argument<String>("token") ?: ""
                        if (token.isNotBlank()) {
                            appCheckPrefs(call.argument<String>("appId") ?: "").edit().putString(APPCHECK_SECRET_KEY, token.trim()).commit()
                        }
                        result.success(null)
                    }

                    "pickFile" -> {
                        pendingPickResult?.success(null)
                        pendingPickResult = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                        }
                        try {
                            startActivityForResult(intent, PICK_REQUEST)
                        } catch (e: ActivityNotFoundException) {
                            pendingPickResult = null
                            result.error("no_picker", "No file picker available", null)
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }

    private fun has(permission: String): Boolean {
        if (Build.VERSION.SDK_INT < 23) return true
        return checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
    }

    private fun status(): Map<String, Boolean> = mapOf(
        "sms" to (has(Manifest.permission.READ_SMS) && has(Manifest.permission.RECEIVE_SMS)),
        "notifications" to (Build.VERSION.SDK_INT < 33 || has(POST_NOTIFICATIONS))
    )

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == PERMISSION_REQUEST) {
            pendingPermissionResult?.success(status())
            pendingPermissionResult = null
        }
    }

    /** Writes the file privately and opens Gmail (or any mail app) with it attached. Returns the app used. */
    private fun emailFile(
        content: String, fileName: String, to: String, subject: String, body: String, chooser: Boolean = false
    ): String {
        val safeName = fileName.replace(Regex("[^A-Za-z0-9._-]"), "_")
        val dir = BackupProvider.dir(this)
        dir.listFiles()?.forEach { if (it.name != safeName) it.delete() }
        File(dir, safeName).writeText(content, Charsets.UTF_8)
        val uri = BackupProvider.uriFor(safeName)

        val send = Intent(Intent.ACTION_SEND).apply {
            type = if (safeName.endsWith(".csv")) "text/csv" else "application/json"
            if (to.isNotBlank()) putExtra(Intent.EXTRA_EMAIL, arrayOf(to.trim()))
            putExtra(Intent.EXTRA_SUBJECT, subject)
            putExtra(Intent.EXTRA_TEXT, body)
            putExtra(Intent.EXTRA_STREAM, uri)
            clipData = ClipData.newRawUri(safeName, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        if (chooser) {
            startActivity(Intent.createChooser(send, subject).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
            return "chooser"
        }
        val gmail = Intent(send).setPackage("com.google.android.gm")
        return try {
            startActivity(gmail)
            "gmail"
        } catch (e: ActivityNotFoundException) {
            startActivity(Intent.createChooser(send, "Send backup").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
            "chooser"
        }
    }

    private fun appCheckPrefs(appId: String): android.content.SharedPreferences {
        fun b64(s: String) = Base64.encodeToString(s.toByteArray(), Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
        val key = b64("[DEFAULT]") + "+" + b64(appId)
        return getSharedPreferences("com.google.firebase.appcheck.debug.store.$key", Context.MODE_PRIVATE)
    }

    private fun signingSha1(): String {
        return try {
            val sigs = if (Build.VERSION.SDK_INT >= 28) {
                val info = packageManager.getPackageInfo(packageName, PackageManager.GET_SIGNING_CERTIFICATES)
                info.signingInfo?.apkContentsSigners
            } else {
                @Suppress("DEPRECATION")
                packageManager.getPackageInfo(packageName, PackageManager.GET_SIGNATURES).signatures
            }
            val first = sigs?.firstOrNull() ?: return ""
            MessageDigest.getInstance("SHA-1").digest(first.toByteArray()).joinToString("") { "%02X".format(it) }
        } catch (e: Exception) {
            ""
        }
    }

    /** Large photos are scaled down (about 4 megapixels) and sent as JPEG; PDFs are sent as they are. */
    private fun shrinkImage(bytes: ByteArray): ByteArray {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return bytes
        var sample = 1
        while (bounds.outWidth.toLong() * bounds.outHeight / (sample.toLong() * sample) > 16_000_000L) sample *= 2
        val bmp = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
            ?: return bytes
        val pixels = bmp.width.toDouble() * bmp.height
        val scale = minOf(1.0, Math.sqrt(4_000_000.0 / pixels), 3600.0 / maxOf(bmp.width, bmp.height))
        val out = if (scale < 0.98) Bitmap.createScaledBitmap(bmp, (bmp.width * scale).toInt(), (bmp.height * scale).toInt(), true) else bmp
        val bos = ByteArrayOutputStream()
        out.compress(Bitmap.CompressFormat.JPEG, 85, bos)
        return bos.toByteArray()
    }

    private fun finishReceipt(read: () -> Pair<String, ByteArray>?) {
        val cb = pendingReceiptResult ?: return
        pendingReceiptResult = null
        Thread {
            try {
                val got = read()
                val reply = got?.let { (mime, raw) ->
                    if (mime.startsWith("image/")) mapOf("mime" to "image/jpeg", "bytes" to shrinkImage(raw))
                    else mapOf("mime" to mime, "bytes" to raw)
                }
                runOnUiThread { cb.success(reply) }
            } catch (e: Exception) {
                runOnUiThread { cb.error("read_failed", e.message, null) }
            } finally {
                receiptPhoto?.delete()
            }
        }.start()
    }

    @Deprecated("Uses the platform activity-result API, which FlutterActivity still forwards")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == CAMERA_REQUEST) {
            val photo = receiptPhoto
            finishReceipt {
                if (resultCode != Activity.RESULT_OK || photo == null || !photo.exists() || photo.length() == 0L) null
                else Pair("image/jpeg", photo.readBytes())
            }
            return
        }
        if (requestCode == RECEIPT_PICK_REQUEST) {
            val uri = data?.data
            finishReceipt {
                if (resultCode != Activity.RESULT_OK || uri == null) null
                else {
                    val mime = contentResolver.getType(uri) ?: "image/jpeg"
                    val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() } ?: throw IllegalStateException("cannot open")
                    Pair(mime, bytes)
                }
            }
            return
        }
        if (requestCode == CREATE_REQUEST) {
            val cb = pendingCreateResult ?: return
            pendingCreateResult = null
            val uri = data?.data
            if (resultCode != Activity.RESULT_OK || uri == null) {
                cb.success(null)
                return
            }
            try {
                contentResolver.takePersistableUriPermission(
                    uri, Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                )
            } catch (e: Exception) {
            }
            cb.success(uri.toString())
            return
        }
        if (requestCode != PICK_REQUEST) return
        val callback = pendingPickResult ?: return
        pendingPickResult = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            callback.success(null)
            return
        }
        Thread {
            try {
                val text = contentResolver.openInputStream(uri)?.use { it.readBytes().toString(Charsets.UTF_8) }
                runOnUiThread { callback.success(text) }
            } catch (e: Exception) {
                runOnUiThread { callback.error("read_failed", e.message, null) }
            }
        }.start()
    }

    private fun readInbox(since: Long, until: Long): List<Map<String, Any>> {
        val out = ArrayList<Map<String, Any>>()
        if (!has(Manifest.permission.READ_SMS)) return out
        val cursor = contentResolver.query(
            Uri.parse("content://sms/inbox"),
            arrayOf("_id", "address", "body", "date"),
            "date > ? AND date <= ?",
            arrayOf(since.toString(), until.toString()),
            "date DESC"
        ) ?: return out
        cursor.use {
            while (it.moveToNext() && out.size < 5000) {
                out.add(
                    mapOf(
                        "id" to it.getLong(0).toString(),
                        "address" to (it.getString(1) ?: ""),
                        "body" to (it.getString(2) ?: ""),
                        "date" to it.getLong(3)
                    )
                )
            }
        }
        return out
    }

    companion object {
        private const val PERMISSION_REQUEST = 4711
        private const val PICK_REQUEST = 4712
        private const val CREATE_REQUEST = 4713
        private const val CAMERA_REQUEST = 4714
        private const val RECEIPT_PICK_REQUEST = 4715
        private const val APPCHECK_SECRET_KEY = "com.google.firebase.appcheck.debug.DEBUG_SECRET"
        const val POST_NOTIFICATIONS = "android.permission.POST_NOTIFICATIONS"
    }
}
