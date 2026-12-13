package com.editorspro.editors_pro

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Log
import androidx.documentfile.provider.DocumentFile
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream

/**
 * Storage Access Framework (SAF) and MediaStore integration.
 *
 * Handles:
 * - Reading content URIs (from SAF file picker) into temp files the Rust engine can access
 * - Writing exported videos to MediaStore (visible in gallery/file manager)
 * - Copying between content:// URIs and file:// paths
 * - Managing temp files for engine processing
 *
 * On Android 13+ (API 33+), apps must use SAF for user-selected files
 * and MediaStore for saving output to shared storage.
 */
object StorageIntegration {

    // Run on the storage task queue. ImageDecoder applies the camera orientation.
    fun decodeGalleryPhoto(context: Context, path: String): String {
        require(Build.VERSION.SDK_INT >= 28) { "This photo needs Android 9 or newer." }
        val source = android.graphics.ImageDecoder.createSource(File(path))
        val bitmap = android.graphics.ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
            decoder.allocator = android.graphics.ImageDecoder.ALLOCATOR_SOFTWARE
            val longest = maxOf(info.size.width, info.size.height)
            if (longest > 4096) {
                val scale = 4096.0 / longest
                decoder.setTargetSize(maxOf(1, (info.size.width * scale).toInt()),
                    maxOf(1, (info.size.height * scale).toInt()))
            }
        }
        try {
            val output = File.createTempFile("photo_", ".png", context.cacheDir)
            try {
                output.outputStream().use {
                    check(bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it))
                }
                return output.absolutePath
            } catch (e: Exception) {
                output.delete()
                throw e
            }
        } finally {
            bitmap.recycle()
        }
    }

    private const val TAG = "StorageIntegration"

    // ─── Content URI to File Path ────────────────────────────────────

    /**
     * Copy a content:// URI to a temporary file that the Rust engine can access.
     *
     * The Rust engine can only read file:// paths, so we need to copy
     * content from SAF URIs to the app's cache directory.
     *
     * @param context Android context
     * @param contentUri The content:// URI from SAF
     * @return The absolute path of the temporary file, or null on error
     */
    fun copyContentUriToTempFile(context: Context, contentUri: Uri): String? {
        var ownedTempFile: File? = null
        return try {
            val fileName = getFileName(context, contentUri) ?: "temp_media_${System.currentTimeMillis()}"
            val tempDir = File(context.cacheDir, "engine_media")
            if (!tempDir.exists() && !tempDir.mkdirs()) throw IOException("Cannot prepare import storage")
            // Provider display names are untrusted and may be reused by many
            // documents. Never overwrite a previous import or accept a path.
            val safeName = fileName.substringAfterLast('/').substringAfterLast('\\')
                .replace(Regex("[^A-Za-z0-9._-]"), "_").takeLast(96)
            val inputStream = context.contentResolver.openInputStream(contentUri)
                ?: throw IOException("The selected file could not be opened")
            inputStream.use { input ->
                val tempFile = File.createTempFile("import-", "-$safeName", tempDir)
                ownedTempFile = tempFile
                FileOutputStream(tempFile).use { output ->
                    input.copyTo(output, 8192)
                    output.fd.sync()
                }
            }
            val completed = ownedTempFile ?: throw IOException("Import did not produce a file")
            if (completed.length() == 0L) throw IOException("The selected file is empty")
            completed.absolutePath
        } catch (e: Exception) {
            ownedTempFile?.delete()
            Log.e(TAG, "Failed to copy content URI to temp file: ${e.message}")
            null
        }
    }

    /**
     * Get the display name from a content URI.
     */
    fun getFileName(context: Context, uri: Uri): String? {
        var name: String? = null

        // Try querying the content resolver
        context.contentResolver.query(uri, null, null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (nameIndex >= 0) {
                    name = cursor.getString(nameIndex)
                }
            }
        }

        // Fallback: extract from URI path
        if (name == null) {
            name = uri.lastPathSegment
        }

        return name
    }

    /**
     * Get the file size from a content URI.
     */
    fun getFileSize(context: Context, uri: Uri): Long {
        context.contentResolver.query(uri, null, null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                if (sizeIndex >= 0) {
                    return cursor.getLong(sizeIndex)
                }
            }
        }
        return 0L
    }

    // ─── MediaStore Integration ──────────────────────────────────────

    /**
     * Save exported media to the MediaStore so it appears in
     * the gallery and file manager.
     *
     * On Android 10+ (API 29+), uses MediaStore to write directly
     * to the Pictures or Movies directory. Older Android versions use public storage.
     *
     * @param context Android context
     * @param sourceFilePath The absolute path of the exported video file
     * @param displayName The display name for the video (e.g., "My Edit.mp4")
     * @param mimeType The MIME type (e.g., "video/mp4")
     * @return The content:// URI of the saved video, or null on error
     */
    fun saveToMediaStore(
        context: Context,
        sourceFilePath: String,
        displayName: String,
        mimeType: String = "video/mp4"
    ): Uri? {
        return try {
            val sourceFile = File(sourceFilePath)
            if (displayName.isBlank() || File(displayName).name != displayName) return null
            if (!sourceFile.isFile) {
                Log.e(TAG, "Source file does not exist: $sourceFilePath")
                return null
            }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                saveToMediaStoreApi29(context, sourceFile, displayName, mimeType)
            } else {
                saveToMediaStoreLegacy(context, sourceFile, displayName, mimeType)
            }
        } catch (e: Exception) {
            Log.e(TAG, "Failed to save to MediaStore: ${e.message}")
            null
        }
    }

    /**
     * Save using MediaStore on Android 10+ (API 29+).
     */
    private fun saveToMediaStoreApi29(
        context: Context,
        sourceFile: File,
        displayName: String,
        mimeType: String
    ): Uri? {
        val photo = mimeType == "image/jpeg" || mimeType == "image/png"
        val parent = if (photo) Environment.DIRECTORY_PICTURES else Environment.DIRECTORY_MOVIES
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, displayName)
            put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
            put(MediaStore.MediaColumns.DATE_ADDED, System.currentTimeMillis() / 1000)
            put(MediaStore.MediaColumns.DATE_MODIFIED, System.currentTimeMillis() / 1000)
            put(MediaStore.MediaColumns.SIZE, sourceFile.length())

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                put(MediaStore.MediaColumns.RELATIVE_PATH, "$parent/EDITORS-PRO")
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
        }

        val collection = if (photo) {
            MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        } else {
            MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        }
        val uri = context.contentResolver.insert(collection, values) ?: return null

        try {
            val output = context.contentResolver.openOutputStream(uri)
                ?: throw IOException("Could not open MediaStore output")
            val copiedBytes = output.use { stream ->
                FileInputStream(sourceFile).use { input ->
                    input.copyTo(stream, 8192)
                }
            }
            if (copiedBytes != sourceFile.length()) {
                throw IOException("MediaStore copy was incomplete")
            }

            // Clear IS_PENDING flag to make the file visible
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                values.clear()
                values.put(MediaStore.MediaColumns.IS_PENDING, 0)
                if (context.contentResolver.update(uri, values, null, null) == 0) {
                    throw IOException("Could not publish MediaStore item")
                }
            }

            Log.i(TAG, "Saved media to MediaStore: $uri")
            return uri
        } catch (e: Exception) {
            Log.e(TAG, "Failed to write to MediaStore: ${e.message}")
            context.contentResolver.delete(uri, null, null)
            return null
        }
    }

    /**
     * Save using legacy file system on Android 9 and below.
     */
    private fun saveToMediaStoreLegacy(
        context: Context,
        sourceFile: File,
        displayName: String,
        mimeType: String
    ): Uri? {
        val photo = mimeType == "image/jpeg" || mimeType == "image/png"
        val parent = if (photo) Environment.DIRECTORY_PICTURES else Environment.DIRECTORY_MOVIES
        val exportDir = File(Environment.getExternalStoragePublicDirectory(parent), "EDITORS-PRO")
        if (!exportDir.exists() && !exportDir.mkdirs()) {
            throw IOException("Could not create $parent/EDITORS-PRO")
        }

        val destFile = File(exportDir, displayName)
        if (!destFile.createNewFile()) throw IOException("An export already uses that name")
        try {
            val copiedBytes = FileInputStream(sourceFile).use { input ->
                FileOutputStream(destFile).use { output ->
                    input.copyTo(output, 8192)
                }
            }
            if (copiedBytes != sourceFile.length()) {
                throw IOException("MediaStore copy was incomplete")
            }
        } catch (e: Exception) {
            destFile.delete()
            throw e
        }

        // Scan the file so it appears in MediaStore
        val intent = Intent(Intent.ACTION_MEDIA_SCANNER_SCAN_FILE).apply {
            data = Uri.fromFile(destFile)
        }
        context.sendBroadcast(intent)

        Log.i(TAG, "Saved media to legacy path: ${destFile.absolutePath}")
        return Uri.fromFile(destFile)
    }

    // ─── Temp File Management ────────────────────────────────────────

    /**
     * Clean up temporary files in the engine_media cache directory.
     *
     * Should be called when the engine is shut down or when the
     * app is low on memory.
     */
    fun cleanupTempFiles(context: Context) {
        val tempDir = File(context.cacheDir, "engine_media")
        if (tempDir.exists() && tempDir.isDirectory) {
            var count = 0
            tempDir.listFiles()?.forEach { file ->
                if (file.isFile && file.delete()) count++
            }
            Log.i(TAG, "Cleaned up $count temp files")
        }
    }

    /**
     * Get the total size of temporary files in the engine_media cache.
     */
    fun getTempFilesSize(context: Context): Long {
        val tempDir = File(context.cacheDir, "engine_media")
        if (!tempDir.exists() || !tempDir.isDirectory) return 0L

        return tempDir.walkTopDown()
            .filter { it.isFile }
            .map { it.length() }
            .sum()
    }

    /**
     * Get the available storage space in bytes.
     */
    fun getAvailableStorageBytes(): Long {
        val stat = android.os.StatFs(Environment.getDataDirectory().path)
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.JELLY_BEAN_MR2) {
            stat.availableBlocksLong * stat.blockSizeLong
        } else {
            @Suppress("DEPRECATION")
            stat.availableBlocks.toLong() * stat.blockSize.toLong()
        }
    }

    /**
     * Delete a content URI from MediaStore.
     *
     * Only works for URIs that the app created.
     */
    fun deleteFromMediaStore(context: Context, uri: Uri): Boolean {
        return try {
            val deleted = context.contentResolver.delete(uri, null, null)
            Log.i(TAG, "Deleted $deleted item(s) from MediaStore")
            deleted > 0
        } catch (e: Exception) {
            Log.e(TAG, "Failed to delete from MediaStore: ${e.message}")
            false
        }
    }
}
