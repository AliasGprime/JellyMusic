package app.jellymusic

import android.Manifest
import android.app.Activity
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors

/**
 * Musique du téléphone : chansons du dossier Musique (mémoire interne et
 * carte SD), lues par Android (MediaStore). Canal « app.jellymusic/local ».
 */
class LocalMusic(private val activity: Activity) {
    private val io = Executors.newSingleThreadExecutor()
    private val covers = Executors.newFixedThreadPool(2)
    private val main = Handler(Looper.getMainLooper())
    private var pendingPermission: MethodChannel.Result? = null

    private val permission =
        if (Build.VERSION.SDK_INT >= 33) Manifest.permission.READ_MEDIA_AUDIO
        else Manifest.permission.READ_EXTERNAL_STORAGE

    fun hasPermission(): Boolean =
        ContextCompat.checkSelfPermission(activity, permission) ==
            PackageManager.PERMISSION_GRANTED

    fun handle(method: String, args: Map<*, *>?, result: MethodChannel.Result) {
        when (method) {
            "hasPermission" -> result.success(hasPermission())
            "requestPermission" -> {
                if (hasPermission()) {
                    result.success(true)
                } else {
                    pendingPermission?.success(false)
                    pendingPermission = result
                    activity.requestPermissions(arrayOf(permission), REQUEST_CODE)
                }
            }
            "songs" -> {
                if (!hasPermission()) {
                    result.success(null)
                    return
                }
                io.execute {
                    val list = try {
                        songs(activity.applicationContext)
                    } catch (e: Exception) {
                        null
                    }
                    main.post { result.success(list) }
                }
            }
            "cover" -> {
                val songId = (args?.get("songId") as? Number)?.toLong()
                val albumId = (args?.get("albumId") as? Number)?.toLong()
                if (songId == null || albumId == null) {
                    result.success(null)
                    return
                }
                covers.execute {
                    val path = try {
                        cover(activity.applicationContext, songId, albumId)
                    } catch (e: Exception) {
                        null
                    }
                    main.post { result.success(path) }
                }
            }
            else -> result.notImplemented()
        }
    }

    /** Réponse de la fenêtre d'autorisation (voir MainActivity). */
    fun onPermissionResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != REQUEST_CODE) return false
        val ok = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        pendingPermission?.success(ok)
        pendingPermission = null
        return true
    }

    private fun songs(ctx: Context): List<Map<String, Any?>> {
        val uri = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        val cols = mutableListOf(
            MediaStore.Audio.Media._ID,
            MediaStore.Audio.Media.TITLE,
            MediaStore.Audio.Media.ARTIST,
            MediaStore.Audio.Media.ALBUM,
            MediaStore.Audio.Media.ALBUM_ID,
            MediaStore.Audio.Media.DURATION,
            MediaStore.Audio.Media.TRACK,
            MediaStore.Audio.Media.YEAR,
            MediaStore.Audio.Media.DISPLAY_NAME,
        )
        if (Build.VERSION.SDK_INT >= 30) {
            cols += MediaStore.Audio.Media.ALBUM_ARTIST
            cols += MediaStore.Audio.Media.GENRE
        }
        // Dossier Musique de chaque stockage (mémoire interne, carte SD).
        val selection: String
        val selArgs: Array<String>
        if (Build.VERSION.SDK_INT >= 29) {
            selection = "${MediaStore.Audio.Media.IS_MUSIC} != 0 AND " +
                "${MediaStore.Audio.Media.RELATIVE_PATH} LIKE ?"
            selArgs = arrayOf("Music/%")
        } else {
            @Suppress("DEPRECATION")
            selection = "${MediaStore.Audio.Media.IS_MUSIC} != 0 AND " +
                "${MediaStore.Audio.Media.DATA} LIKE ?"
            selArgs = arrayOf("%/Music/%")
        }
        val out = mutableListOf<Map<String, Any?>>()
        ctx.contentResolver.query(uri, cols.toTypedArray(), selection, selArgs, null)
            ?.use { c ->
                fun str(name: String): String? {
                    val i = c.getColumnIndex(name)
                    return if (i < 0 || c.isNull(i)) null else c.getString(i)
                }
                fun long(name: String): Long? {
                    val i = c.getColumnIndex(name)
                    return if (i < 0 || c.isNull(i)) null else c.getLong(i)
                }
                while (c.moveToNext()) {
                    val id = long(MediaStore.Audio.Media._ID) ?: continue
                    out += mapOf(
                        "id" to id,
                        "uri" to ContentUris.withAppendedId(uri, id).toString(),
                        "title" to (str(MediaStore.Audio.Media.TITLE)
                            ?: str(MediaStore.Audio.Media.DISPLAY_NAME)),
                        "artist" to str(MediaStore.Audio.Media.ARTIST),
                        "albumArtist" to
                            if (Build.VERSION.SDK_INT >= 30) str(MediaStore.Audio.Media.ALBUM_ARTIST) else null,
                        "album" to str(MediaStore.Audio.Media.ALBUM),
                        "albumId" to long(MediaStore.Audio.Media.ALBUM_ID),
                        "duration" to long(MediaStore.Audio.Media.DURATION),
                        "track" to long(MediaStore.Audio.Media.TRACK),
                        "year" to long(MediaStore.Audio.Media.YEAR),
                        "genre" to
                            if (Build.VERSION.SDK_INT >= 30) str(MediaStore.Audio.Media.GENRE) else null,
                    )
                }
            }
        return out
    }

    /**
     * Pochette d'un album : image intégrée à une de ses chansons, enregistrée
     * dans le cache de l'application. Null si la chanson n'en a pas.
     */
    private fun cover(ctx: Context, songId: Long, albumId: Long): String? {
        val dir = File(ctx.cacheDir, "local_covers").apply { mkdirs() }
        val file = File(dir, "$albumId.jpg")
        val none = File(dir, "$albumId.none")
        if (file.exists()) return file.absolutePath
        if (none.exists()) return null
        val song = ContentUris.withAppendedId(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, songId)
        val r = MediaMetadataRetriever()
        val bytes = try {
            r.setDataSource(ctx, song)
            r.embeddedPicture
        } finally {
            r.release()
        }
        if (bytes == null) {
            none.createNewFile()
            return null
        }
        // Image réduite (les pochettes intégrées sont parfois énormes).
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= 600) sample *= 2
        val bmp = BitmapFactory.decodeByteArray(
            bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample },
        ) ?: return null
        val tmp = File(dir, "$albumId.tmp")
        FileOutputStream(tmp).use {
            bmp.compress(android.graphics.Bitmap.CompressFormat.JPEG, 88, it)
        }
        tmp.renameTo(file)
        return file.absolutePath
    }

    companion object {
        const val REQUEST_CODE = 4204
    }
}
