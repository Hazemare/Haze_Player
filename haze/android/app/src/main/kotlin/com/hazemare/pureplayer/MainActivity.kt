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
 */
class MainActivity : FlutterActivity() {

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
}
