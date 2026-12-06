package com.hazemare.pureplayer

import android.app.Activity
import android.content.ContentResolver
import android.content.Intent
import android.database.Cursor
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * 基于 SAF（Storage Access Framework）的文件夹访问通道。
 *
 * 为什么不用 file_picker 返回的路径：Android 11+ 的分区存储下，第三方 App 拿到的
 * 形如 /storage/emulated/0/Movies 的路径并不能用 File 直接读，而 SAF 的文档树 URI
 * 配合 openFileDescriptor 才是官方允许的读法。
 *
 * 朗读/播放走 detachFd：把 fd 交给 Dart，由 mpv 通过 /proc/self/fd/N 直接读，
 * 避免把整个文件代理一遍造成吞吐瓶颈。
 *
 * 继承 AudioServiceActivity 而不是 FlutterActivity：媒体通知要求 Dart 侧与前台
 * Service 共用同一个 FlutterEngine，audio_service 只能在它自己的 Activity 基类里
 * 装好那套共享引擎。configureFlutterEngine 照旧可用，通道不受影响。
 */
class MainActivity : com.ryanheise.audioservice.AudioServiceActivity() {

    companion object {
        private const val CHANNEL = "com.hazemare.pureplayer/storage"
        private const val REQ_PICK_TREE = 0x5A11
    }

    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    private var pendingPick: MethodChannel.Result? = null

    /** 已 detach 给 Dart 的 fd，保证播放期间不被回收。 */
    private val openFds = HashMap<Int, ParcelFileDescriptor>()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "pickDirectory" -> pickDirectory(result)
                "listChildren" -> runIo(result) { listChildren(call.argument("treeUri")!!, call.argument("documentId")!!) }
                "openDocument" -> runIo(result) { openDocument(call.argument("treeUri")!!, call.argument("documentId")!!) }
                "readHead" -> runIo(result) {
                    readHead(
                        call.argument("treeUri")!!,
                        call.argument("documentId")!!,
                        call.argument<Int>("maxBytes") ?: 262144
                    )
                }
                "readRange" -> runIo(result) {
                    readRange(
                        call.argument("treeUri")!!,
                        call.argument("documentId")!!,
                        (call.argument<Number>("offset") ?: 0).toLong(),
                        (call.argument<Number>("length") ?: 262144).toInt()
                    )
                }
                "releaseFd" -> {
                    val fd = (call.argument<Int>("fd")) ?: -1
                    openFds.remove(fd)?.close()
                    result.success(true)
                }
                "treeDisplayName" -> runIo(result) { treeDisplayName(call.argument("treeUri")!!) }
                "queryMediaStore" -> runIo(result) { queryMediaStore(call.argument<String>("kind") ?: "audio") }
                "readRangeUri" -> runIo(result) {
                    readRangeUri(
                        call.argument("uri")!!,
                        (call.argument<Number>("offset") ?: 0).toLong(),
                        (call.argument<Number>("length") ?: 262144).toInt()
                    )
                }
                "statUri" -> runIo(result) { statUri(call.argument("uri")!!) }
                else -> result.notImplemented()
            }
        }
    }

    private fun <T> runIo(result: MethodChannel.Result, block: () -> T) {
        io.execute {
            try {
                val value = block()
                main.post { result.success(value) }
            } catch (t: Throwable) {
                main.post { result.error("saf_error", t.message ?: t.javaClass.simpleName, null) }
            }
        }
    }

    // ---------------------------------------------------------------- 选择目录

    private fun pickDirectory(result: MethodChannel.Result) {
        if (pendingPick != null) {
            result.error("busy", "已有目录选择器在等待结果", null)
            return
        }
        pendingPick = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
            )
        }
        try {
            startActivityForResult(intent, REQ_PICK_TREE)
        } catch (t: Throwable) {
            pendingPick = null
            result.error("no_picker", t.message ?: "无法打开系统目录选择器", null)
        }
    }

    @Deprecated("startActivityForResult 仍是最省依赖的写法，与 Flutter 的 Activity 基类配合良好")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQ_PICK_TREE) return

        val result = pendingPick
        pendingPick = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result?.success(null)
            return
        }
        // 没有这步持久化授权，App 重启后同一棵树就读不了了。
        try {
            contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION
            )
        } catch (_: SecurityException) {
            // 个别 ROM 会拒绝，仍可本次会话内使用。
        }
        runIo(result ?: return) {
            mapOf(
                "uri" to uri.toString(),
                "name" to treeDisplayName(uri.toString()),
                "documentId" to (DocumentsContract.getTreeDocumentId(uri) ?: "")
            )
        }
    }

    // ---------------------------------------------------------------- 读写

    private fun childUri(treeUri: String, documentId: String): Uri =
        DocumentsContract.buildChildDocumentsUriUsingTree(Uri.parse(treeUri), documentId)

    private fun listChildren(treeUri: String, documentId: String): List<Map<String, Any?>> {
        val uri = childUri(treeUri, documentId)
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED
        )
        val out = ArrayList<Map<String, Any?>>()
        val cursor: Cursor? = contentResolver.query(uri, projection, null, null, null)
        cursor?.use {
            val iDoc = it.getColumnIndexOrThrow(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
            val iName = it.getColumnIndexOrThrow(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
            val iMime = it.getColumnIndexOrThrow(DocumentsContract.Document.COLUMN_MIME_TYPE)
            val iSize = it.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
            val iMod = it.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
            while (it.moveToNext()) {
                val mime = it.getString(iMime) ?: ""
                out.add(
                    mapOf(
                        "documentId" to it.getString(iDoc),
                        "name" to it.getString(iName),
                        "mime" to mime,
                        "isDir" to (mime == DocumentsContract.Document.MIME_TYPE_DIR),
                        "size" to if (iSize >= 0 && !it.isNull(iSize)) it.getLong(iSize) else 0L,
                        "mtime" to if (iMod >= 0 && !it.isNull(iMod)) it.getLong(iMod) else 0L
                    )
                )
            }
        }
        return out
    }

    private fun openDocument(treeUri: String, documentId: String): Map<String, Any?> {
        val uri = DocumentsContract.buildDocumentUriUsingTree(Uri.parse(treeUri), documentId)
        val pfd = contentResolver.openFileDescriptor(uri, "r")
            ?: throw IllegalStateException("无法打开文档：$documentId")
        val size = pfd.statSize
        val raw = pfd.detachFd()
        openFds[raw] = pfd
        return mapOf("fd" to raw, "size" to size)
    }

    /**
     * 读文件头若干字节。
     *
     * 标签解析（ID3 / FLAC / MP4 atoms）只需要开头一两百 KB。
     * 为什么不在 Dart 侧用 fd：分区存储下 `/proc/self/fd/N` 会被内核按真实路径重新打开，
     * 直接 Permission denied（真机实测 errno 13）。所以字节必须由原生侧读出来。
     */
    private fun readHead(treeUri: String, documentId: String, maxBytes: Int): ByteArray {
        val uri = DocumentsContract.buildDocumentUriUsingTree(Uri.parse(treeUri), documentId)
        contentResolver.openInputStream(uri)?.use { input ->
            val buffer = ByteArray(maxBytes)
            var total = 0
            while (total < maxBytes) {
                val read = input.read(buffer, total, maxBytes - total)
                if (read <= 0) break
                total += read
            }
            return buffer.copyOf(total)
        }
        throw IllegalStateException("无法读取文档：$documentId")
    }

    /**
     * 从 [offset] 起读 [length] 字节。
     *
     * 供本地 HTTP 网关做 Range 续传用。为什么不把 fd 交给 mpv 直接读：
     * `fd://` 是无长度流，mpv 拿不到时长也就不能 seek —— 播放器会卡在 0:00 且进度条拖不动。
     * 走 HTTP 才有 Content-Length 和 Range，mpv 才能正确 seek。
     */
    private fun readRange(treeUri: String, documentId: String, offset: Long, length: Int): ByteArray {
        val uri = DocumentsContract.buildDocumentUriUsingTree(Uri.parse(treeUri), documentId)
        val pfd = contentResolver.openFileDescriptor(uri, "r")
            ?: throw IllegalStateException("无法打开文档：$documentId")
        pfd.use { descriptor ->
            java.io.FileInputStream(descriptor.fileDescriptor).use { input ->
                input.channel.position(offset)
                val buffer = ByteArray(length)
                var total = 0
                while (total < length) {
                    val read = input.read(buffer, total, length - total)
                    if (read <= 0) break
                    total += read
                }
                return buffer.copyOf(total)
            }
        }
    }

    private fun treeDisplayName(treeUri: String): String {
        val uri = Uri.parse(treeUri)
        val docId = try {
            DocumentsContract.getTreeDocumentId(uri)
        } catch (_: Throwable) {
            null
        }
        if (docId == null) return uri.lastPathSegment ?: "已选目录"
        return try {
            val docUri = DocumentsContract.buildDocumentUriUsingTree(uri, docId)
            val cursor = contentResolver.query(
                docUri,
                arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
                null, null, null
            )
            cursor?.use { if (it.moveToFirst()) it.getString(0) else null } ?: docId
        } catch (_: Throwable) {
            docId
        }
    }

    /**
     * 扫 MediaStore，返回本机全部音频或视频。
     *
     * 这里刻意只返回**列名 + content URI**，不返回 fd：
     * 播放走 [readRangeUri] 由本地 HTTP 网关转成带 Range 的 URL，mpv 才能拿到时长并 seek。
     *
     * 投影用字符串常量而不是 `MediaStore.MediaColumns.*` 之类：`relative_path`
     * 是 API 29 才有的，minSdk 24 上直接查询会抛。下面这几个列名从 API 1 就在。
     */
    private fun queryMediaStore(kind: String): List<Map<String, Any?>> {
        val isAudio = kind == "audio"
        val collection = if (isAudio) {
            android.provider.MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        } else {
            android.provider.MediaStore.Video.Media.EXTERNAL_CONTENT_URI
        }
        val projection = if (isAudio) {
            arrayOf("_id", "_display_name", "_data", "_size", "duration", "mime_type", "date_modified", "album", "artist")
        } else {
            arrayOf("_id", "_display_name", "_data", "_size", "duration", "mime_type", "date_modified")
        }

        val rows = ArrayList<Map<String, Any?>>()
        contentResolver.query(collection, projection, null, null, "date_modified DESC")?.use { c ->
            val iId = c.getColumnIndex("_id")
            val iName = c.getColumnIndex("_display_name")
            val iData = c.getColumnIndex("_data")
            val iSize = c.getColumnIndex("_size")
            val iDur = c.getColumnIndex("duration")
            val iMime = c.getColumnIndex("mime_type")
            val iMod = c.getColumnIndex("date_modified")
            val iAlbum = c.getColumnIndex("album")
            val iArtist = c.getColumnIndex("artist")

            while (c.moveToNext()) {
                if (iId < 0) break
                val id = c.getLong(iId)
                rows.add(
                    mapOf(
                        "id" to id.toString(),
                        "uri" to android.content.ContentUris.withAppendedId(collection, id).toString(),
                        "name" to if (iName >= 0) c.getString(iName) else null,
                        "path" to if (iData >= 0) c.getString(iData) else null,
                        "size" to if (iSize >= 0) c.getLong(iSize) else 0L,
                        "durationMs" to if (iDur >= 0) c.getLong(iDur) else 0L,
                        "mime" to if (iMime >= 0) c.getString(iMime) else null,
                        "dateModified" to if (iMod >= 0) c.getLong(iMod) else 0L,
                        "album" to if (iAlbum >= 0) c.getString(iAlbum) else null,
                        "artist" to if (iArtist >= 0) c.getString(iArtist) else null,
                        "kind" to kind
                    )
                )
            }
        }
        return rows
    }

    /** 按 content URI 读一段字节，供网关的 Range 回源。 */
    private fun readRangeUri(uriString: String, offset: Long, length: Int): ByteArray {
        val pfd = contentResolver.openFileDescriptor(Uri.parse(uriString), "r")
            ?: throw IllegalStateException("无法打开：$uriString")
        pfd.use { descriptor ->
            java.io.FileInputStream(descriptor.fileDescriptor).use { input ->
                input.channel.position(offset)
                val buffer = ByteArray(length)
                var total = 0
                while (total < length) {
                    val read = input.read(buffer, total, length - total)
                    if (read <= 0) break
                    total += read
                }
                return buffer.copyOf(total)
            }
        }
    }

    /**
     * content URI 对应的文件长度。
     *
     * MediaStore 的 `_size` 偶尔是 0（刚写入、或提供方没填）。长度一旦是 0，
     * 网关就无法给出 Content-Length，mpv 又会退化成"无长度流"——时长和 seek 全没了。
     * 所以拿不到大小时补一次 stat。
     */
    private fun statUri(uriString: String): Long {
        val pfd = contentResolver.openFileDescriptor(Uri.parse(uriString), "r") ?: return 0L
        return pfd.use { it.statSize }
    }
}
