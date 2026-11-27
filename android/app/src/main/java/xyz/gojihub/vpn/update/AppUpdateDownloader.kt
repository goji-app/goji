package xyz.gojihub.vpn.update

import android.app.DownloadManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Environment
import android.util.Log
import androidx.core.content.FileProvider
import androidx.core.content.pm.PackageInfoCompat
import xyz.gojihub.vpn.BuildConfig
import xyz.gojihub.vpn.util.AppLogger
import xyz.gojihub.vpn.util.LogCategory
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.util.concurrent.Executors

private const val PREFS_NAME = "godji_update_download"
private const val KEY_DOWNLOAD_ID = "download_id"
private const val KEY_PENDING_VERSION = "pending_version"
private const val KEY_PENDING_SHA256 = "pending_sha256"
private const val TAG = "GodjiUpdate"
private const val MAX_APK_BYTES = 256L * 1024 * 1024
private val SHA256_PATTERN = Regex("[a-fA-F0-9]{64}")

data class DownloadStatus(val status: Int, val percent: Int)

/** Загрузка APK-обновления через системный DownloadManager (переживает сворачивание и даже
 *  убийство процесса приложения, умеет ретраи — писать это заново поверх голого OkHttp не
 *  было смысла) и установка через системный экран, скачанный файл отдаётся ему через
 *  FileProvider (Android 7+ запрещает передавать file://-URI между приложениями). */
object AppUpdateDownloader {

    fun fileNameFor(version: String) = "Goji-$version.apk"

    fun startDownload(context: Context, apkUrl: String, version: String, sha256: String? = null): Long {
        require(AppUpdateChecker.validVersion(version) && AppUpdateChecker.isNewer(version, BuildConfig.VERSION_NAME))
        require(sha256 != null && SHA256_PATTERN.matches(sha256))
        val url = Uri.parse(apkUrl)
        require(url.scheme == "https" && !url.host.isNullOrBlank())
        val fileName = fileNameFor(version)
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        // Прошлая загрузка ещё не завершилась (ушёл с экрана — опрос прогресса умер, а
        // DownloadManager продолжает качать): снимаем её, иначе вторая закачка качает те же
        // ~100 МБ параллельно в тот же файл.
        val previousId = prefs.getLong(KEY_DOWNLOAD_ID, -1L)
        if (previousId != -1L) {
            runCatching { context.getSystemService(DownloadManager::class.java).remove(previousId) }
                .onFailure { Log.d(TAG, "startDownload: не удалось снять прошлую загрузку $previousId — ${it.message}") }
        }
        // Стереть возможный недокачанный файл от прошлой попытки с тем же именем — иначе
        // DownloadManager иногда дописывает поверх старого частичного файла молча.
        File(context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS), fileName)
            .takeIf { it.exists() }?.delete()

        val request = DownloadManager.Request(url)
            .setTitle("Goji VPN $version")
            .setDescription("Загрузка обновления")
            .setDestinationInExternalFilesDir(context, Environment.DIRECTORY_DOWNLOADS, fileName)
            .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
            .setMimeType("application/vnd.android.package-archive")
        val id = context.getSystemService(DownloadManager::class.java).enqueue(request)
        Log.d(TAG, "startDownload: enqueued id=$id url=$apkUrl -> $fileName")
        prefs.edit()
            .putLong(KEY_DOWNLOAD_ID, id)
            .putString(KEY_PENDING_VERSION, version)
            .putString(KEY_PENDING_SHA256, sha256)
            .apply()
        return id
    }

    fun queryStatus(context: Context, downloadId: Long): DownloadStatus? {
        val dm = context.getSystemService(DownloadManager::class.java)
        dm.query(DownloadManager.Query().setFilterById(downloadId))?.use { c ->
            if (!c.moveToFirst()) {
                Log.d(TAG, "queryStatus: id=$downloadId — нет строки в DownloadManager")
                return null
            }
            val status = c.getInt(c.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS))
            val total = c.getLong(c.getColumnIndexOrThrow(DownloadManager.COLUMN_TOTAL_SIZE_BYTES))
            val downloaded = c.getLong(c.getColumnIndexOrThrow(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR))
            val percent = if (total > 0) ((downloaded * 100) / total).toInt() else 0
            // reason — код ошибки/причины паузы (см. DownloadManager.ERROR_*/PAUSED_*), не имеет
            // смысла для STATUS_RUNNING/SUCCESSFUL, но критичен для диагностики зависаний/ошибок.
            val reason = c.getInt(c.getColumnIndexOrThrow(DownloadManager.COLUMN_REASON))
            Log.d(TAG, "queryStatus: id=$downloadId status=$status reason=$reason downloaded=$downloaded/$total ($percent%)")
            return DownloadStatus(status, percent)
        }
        return null
    }

    fun installDownloaded(context: Context, id: Long, version: String, expectedSha256: String?) {
        if (!AppUpdateChecker.validVersion(version) || !AppUpdateChecker.isNewer(version, BuildConfig.VERSION_NAME) ||
            expectedSha256 == null || !SHA256_PATTERN.matches(expectedSha256)) return

        val dm = context.getSystemService(DownloadManager::class.java)
        val dir = File(context.cacheDir, "verified-updates")
        var staged: File? = null
        try {
            if (!dir.isDirectory && !dir.mkdirs()) throw IOException("Cannot create update cache")
            val expiry = System.currentTimeMillis() - 24 * 60 * 60 * 1000L
            dir.listFiles()?.filter { it.lastModified() < expiry }?.forEach { it.delete() }
            val file = File.createTempFile("Goji-$version-", ".apk", dir)
            staged = file
            val digest = MessageDigest.getInstance("SHA-256")
            dm.openDownloadedFile(id).use { descriptor ->
                // AutoCloseInputStream owns its descriptor.
                android.os.ParcelFileDescriptor.AutoCloseInputStream(descriptor.dup()).use { input ->
                    file.outputStream().use { output ->
                        val buffer = ByteArray(64 * 1024)
                        var size = 0L
                        while (true) {
                            val read = input.read(buffer)
                            if (read == -1) break
                            size += read
                            if (size > MAX_APK_BYTES) throw IOException("APK exceeds size limit")
                            digest.update(buffer, 0, read)
                            output.write(buffer, 0, read)
                        }
                    }
                }
            }
            val actual = digest.digest().joinToString("") { "%02x".format(it) }
            if (!actual.equals(expectedSha256, ignoreCase = true) || !isOwnUpdate(context, file, version)) {
                throw IOException("APK failed integrity or identity checks")
            }
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            context.startActivity(intent)
            staged = null // Системный установщик откроет URI отдельно.
        } catch (error: Exception) {
            AppLogger.e(context, LogCategory.MAIN, TAG, "Не удалось подготовить обновление $version", error)
        } finally {
            staged?.delete()
        }
    }

    @Suppress("DEPRECATION")
    private fun isOwnUpdate(context: Context, file: File, version: String): Boolean {
        val pm = context.packageManager
        val archive = pm.getPackageArchiveInfo(file.path, PackageManager.GET_SIGNATURES) ?: return false
        val installed = pm.getPackageInfo(context.packageName, PackageManager.GET_SIGNATURES)
        val signers = installed.signatures?.toSet().orEmpty()
        return archive.packageName == context.packageName && archive.versionName == version &&
            PackageInfoCompat.getLongVersionCode(archive) > PackageInfoCompat.getLongVersionCode(installed) &&
            signers.isNotEmpty() && signers == archive.signatures?.toSet()
    }
}

/** DownloadManager переживает смерть процесса приложения — регистрация только в манифесте,
 *  не динамическая (см. AndroidManifest.xml). Как только наша загрузка (сверяем по
 *  download_id, сохранённому в startDownload — DOWNLOAD_COMPLETE приходит для ЛЮБой закачки
 *  через DownloadManager в системе, не только нашей) завершилась успешно, сразу открываем
 *  системный экран установки — пользователю остаётся только подтвердить, отдельно заходить
 *  в приложение не нужно. */
class UpdateDownloadReceiver : BroadcastReceiver() {
    private companion object {
        val installer = Executors.newSingleThreadExecutor()
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != DownloadManager.ACTION_DOWNLOAD_COMPLETE) return
        val id = intent.getLongExtra(DownloadManager.EXTRA_DOWNLOAD_ID, -1L)
        Log.d(TAG, "UpdateDownloadReceiver: получен DOWNLOAD_COMPLETE, id=$id")
        if (id == -1L) return
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val expectedId = prefs.getLong(KEY_DOWNLOAD_ID, -1L)
        val version = prefs.getString(KEY_PENDING_VERSION, null)
        val sha256 = prefs.getString(KEY_PENDING_SHA256, null)
        if (id != expectedId || version == null) {
            Log.d(TAG, "UpdateDownloadReceiver: id=$id не совпадает с ожидаемым $expectedId (version=$version) — не наша загрузка, игнорирую")
            return
        }
        val status = AppUpdateDownloader.queryStatus(context, id) ?: return
        if (status.status == DownloadManager.STATUS_SUCCESSFUL) {
            Log.d(TAG, "UpdateDownloadReceiver: загрузка $version успешна, запускаю установку")
            val pending = goAsync()
            installer.execute {
                try {
                    if (prefs.getLong(KEY_DOWNLOAD_ID, -1L) == id) {
                        AppUpdateDownloader.installDownloaded(context.applicationContext, id, version, sha256)
                    }
                } finally {
                    pending.finish()
                }
            }
        } else {
            Log.w(TAG, "UpdateDownloadReceiver: загрузка $version завершилась неуспешно, status=${status.status}")
            AppLogger.e(context, LogCategory.MAIN, TAG, "Загрузка обновления $version завершилась неуспешно (status=${status.status})")
        }
    }
}
