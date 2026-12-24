package com.hazemare.pureplayer

import android.app.Activity
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.app.RecoverableSecurityException
import android.content.BroadcastReceiver
import android.content.ContentResolver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.database.Cursor
import android.graphics.drawable.Icon
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Handler
import android.os.Build
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.util.Rational
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * 基于 SAF（Storage Access Framework）的文件夹访问通道。
 *
 * 为什么不用 file_picker 返回的路径：Android 11+ 的分区存储下，第三方 App 拿到的
 * 形如 /storage/emulated/0/Movies 的路径并不能用 File 直接读，而 SAF 的文档树 URI
 * 配合 openFileDescriptor 才是官方允许的读法。
 *
 * 播放走本地 HTTP 网关（readRange 回源）；openDocument 把 fd 号交给
 * Dart 备用，所有权留在 ParcelFileDescriptor 手里，releaseFd 时释放。
 *
 * 继承 AudioServiceActivity 而不是 FlutterActivity：媒体通知要求 Dart 侧与前台
 * Service 共用同一个 FlutterEngine，audio_service 只能在它自己的 Activity 基类里
 * 装好那套共享引擎。configureFlutterEngine 照旧可用，通道不受影响。
 */
class MainActivity : com.ryanheise.audioservice.AudioServiceActivity() {

    companion object {
        private const val CHANNEL = "com.hazemare.pureplayer/storage"
        private const val PIP_CHANNEL = "com.hazemare.pureplayer/pip"
        private const val PIP_ACTION_PLAY_PAUSE =
            "com.hazemare.pureplayer.PIP_PLAY_PAUSE"
        private const val REQ_PICK_TREE = 0x5A11
        private const val REQ_MEDIA_CONSENT = 0x5A12
    }

    private val main = Handler(Looper.getMainLooper())

    /**
     * 扫描/元数据/写操作队列：单线程串行，避免扫描与写操作互相踩。
     *
     * 播放读（readRange/readRangeUri/statUri）单独走 [readPool]
     * （中危 bug 10：此前全部共用单线程，网关每 256KB 一次通道
     * 调用与扫描 listChildren、标签 readHead 互相排队，大码率
     * seek/播放时卡顿，扫描时播放更明显）。
     */
    private val io = Executors.newSingleThreadExecutor()
    private val readPool = Executors.newFixedThreadPool(4)
    private var pendingPick: MethodChannel.Result? = null
    private var channel: MethodChannel? = null

    /**
     * MediaStore 写/删授权弹窗的待回结果与授权后要重试的操作。
     * 用户拒绝时回 false（不是错误），Dart 侧提示「未授权，未做修改」。
     */
    private var pendingConsent: MethodChannel.Result? = null
    private var pendingConsentRetry: (() -> Any?)? = null

    /** DLNA SSDP 发现期间的 Wi-Fi 组播锁。 */
    private var multicastLock: WifiManager.MulticastLock? = null

    /**
     * 冷启动「打开方式」带进来的文件。Dart 侧还没就绪时先存这里，
     * Dart 启动后用 getInitialExternalIntent 取走（取走即清，避免重复播放）。
     */
    private var pendingExternalIntent: Map<String, Any?>? = null

    /**
     * 已交给 Dart 的 fd 及其 ParcelFileDescriptor，保证播放期间
     * 不被回收。fd 所有权留在 pfd 手里（不 detachFd），releaseFd
     * 时 pfd.close() 才能真正关掉（中危 bug 11：detach 后所有权
     * 已转移，pfd.close() 关不掉裸 fd，句柄泄漏）。
     * 通道回调在主线程、openDocument 在 io 线程，故用并发 map。
     */
    private val openFds = ConcurrentHashMap<Int, ParcelFileDescriptor>()

    // ---------------------------------------------------------------- 画中画
    //
    // 状态由 Dart 侧声明：视频播放页播放中 setAutoPip(true)，
    // 暂停/切音频/离开播放页 setAutoPip(false)。Home 手势自动进入：
    // API 31+ 用 PictureInPictureParams.setAutoEnterEnabled（系统
    // 在用户离开时自己进），API 26~30 靠 onUserLeaveHint 手动进。
    // PiP 窗口播放/暂停按钮走 RemoteAction + 广播回 Dart 控制器。

    private var pipChannel: MethodChannel? = null
    private var pipAutoWanted = false
    private var pipAspectNum = 16
    private var pipAspectDen = 9
    private var pipPlaying = false

    private val pipReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == PIP_ACTION_PLAY_PAUSE) {
                pipChannel?.invokeMethod("onPipAction", "playPause")
            }
        }
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        // 注册失败（如厂商 ROM 限制）不能崩启动：PiP 按钮降级即可。
        try {
            val filter = IntentFilter(PIP_ACTION_PLAY_PAUSE)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(pipReceiver, filter, RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("UnspecifiedRegisterReceiverFlag")
                registerReceiver(pipReceiver, filter)
            }
        } catch (e: Throwable) {
            android.util.Log.w("Haze", "PiP receiver 注册失败，降级", e)
        }
    }

    private fun pipSupported(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    private fun buildPipParams(): PictureInPictureParams {
        val builder = PictureInPictureParams.Builder()
            .setAspectRatio(Rational(pipAspectNum, pipAspectDen))
            .setActions(listOf(pipPlayPauseAction()))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setAutoEnterEnabled(pipAutoWanted)
        }
        return builder.build()
    }

    private fun pipPlayPauseAction(): RemoteAction {
        val intent = Intent(PIP_ACTION_PLAY_PAUSE).setPackage(packageName)
        val pending = PendingIntent.getBroadcast(
            this,
            0,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val icon = Icon.createWithResource(
            this,
            if (pipPlaying) android.R.drawable.ic_media_pause
            else android.R.drawable.ic_media_play
        )
        val title = if (pipPlaying) "暂停" else "播放"
        return RemoteAction(icon, title, title, pending)
    }

    private fun refreshPipParams() {
        if (!pipSupported()) return
        try {
            setPictureInPictureParams(buildPipParams())
        } catch (_: Throwable) {
            // 个别 ROM 在非 PiP 状态下拒绝更新参数，忽略即可，
            // 真正进入时 enterPipNow 会带最新参数。
        }
    }

    private fun enterPipNow(): Boolean {
        if (!pipSupported()) return false
        return try {
            enterPictureInPictureMode(buildPipParams())
        } catch (_: Throwable) {
            // 用户在系统设置里关了本应用的 PiP 权限等情形会抛/返回 false。
            false
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        // API 31+ 由 setAutoEnterEnabled 处理，这里只补 26~30。
        if (pipAutoWanted && pipPlaying &&
            Build.VERSION.SDK_INT in Build.VERSION_CODES.O until Build.VERSION_CODES.S
        ) {
            enterPipNow()
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        pipChannel?.invokeMethod("onPipModeChanged", isInPictureInPictureMode)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val pip = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PIP_CHANNEL)
        pipChannel = pip
        pip.setMethodCallHandler { call, result ->
            when (call.method) {
                "isSupported" -> result.success(pipSupported())
                "enterPip" -> {
                    pipAspectNum = call.argument<Int>("aspectNum") ?: 16
                    pipAspectDen = call.argument<Int>("aspectDen") ?: 9
                    pipPlaying = call.argument<Boolean>("playing") ?: false
                    result.success(enterPipNow())
                }
                "setAutoPip" -> {
                    pipAutoWanted = call.argument<Boolean>("enabled") ?: false
                    pipAspectNum = call.argument<Int>("aspectNum") ?: pipAspectNum
                    pipAspectDen = call.argument<Int>("aspectDen") ?: pipAspectDen
                    pipPlaying = call.argument<Boolean>("playing") ?: pipPlaying
                    refreshPipParams()
                    result.success(true)
                }
                "updatePipState" -> {
                    pipPlaying = call.argument<Boolean>("playing") ?: pipPlaying
                    // 只在 PiP 中或已声明自动进入时才需要刷新按钮图标。
                    if (pipAutoWanted ||
                        (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                            isInPictureInPictureMode)
                    ) {
                        refreshPipParams()
                    }
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        this.channel = channel
        // 冷启动 intent 在引擎配置前就已到达，先解析存好等 Dart 来取。
        captureExternalIntent(intent, notifyDart = false)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialExternalIntent" -> {
                    val pending = pendingExternalIntent
                    pendingExternalIntent = null
                    result.success(pending)
                }
                // 外部打开进入时返回即退出应用：停掉任务而不是只关页面。
                "exitApp" -> {
                    result.success(true)
                    finishAndRemoveTask()
                }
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
                "readRange" -> runRead(result) {
                    readRange(
                        call.argument("treeUri")!!,
                        call.argument("documentId")!!,
                        (call.argument<Number>("offset") ?: 0).toLong(),
                        (call.argument<Number>("length") ?: 262144).toInt()
                    )
                }
                "releaseFd" -> {
                    val fd = (call.argument<Int>("fd")) ?: -1
                    // pfd 持有 fd 所有权，close 真正释放（bug 11）。
                    openFds.remove(fd)?.close()
                    result.success(true)
                }
                "treeDisplayName" -> runIo(result) { treeDisplayName(call.argument("treeUri")!!) }
                "queryMediaStore" -> runIo(result) { queryMediaStore(call.argument<String>("kind") ?: "audio") }
                "readRangeUri" -> runRead(result) {
                    readRangeUri(
                        call.argument("uri")!!,
                        (call.argument<Number>("offset") ?: 0).toLong(),
                        (call.argument<Number>("length") ?: 262144).toInt()
                    )
                }
                "statUri" -> runRead(result) { statUri(call.argument("uri")!!) }
                // 源文件操作：SAF 重命名/删除/覆写 + 可写授权查询。
                "treeHasWriteAccess" -> runIo(result) { treeHasWriteAccess(call.argument("treeUri")!!) }
                "documentFlags" -> runIo(result) {
                    documentFlags(call.argument("treeUri")!!, call.argument("documentId")!!)
                }
                "renameDocument" -> runIo(result) {
                    renameDocument(
                        call.argument("treeUri")!!,
                        call.argument("documentId")!!,
                        call.argument("newName")!!
                    )
                }
                "deleteDocument" -> runIo(result) {
                    deleteDocument(call.argument("treeUri")!!, call.argument("documentId")!!)
                }
                "writeDocumentBytes" -> runIo(result) {
                    writeDocumentBytes(
                        call.argument("treeUri")!!,
                        call.argument("documentId")!!,
                        call.argument<ByteArray>("bytes")!!
                    )
                }
                // MediaStore 重命名/删除/覆写：可能弹系统授权，单独走同意流程。
                "renameMediaStore" -> mediaStoreOp(result) {
                    renameMediaStore(call.argument("uri")!!, call.argument("newName")!!)
                }
                "deleteMediaStore" -> mediaStoreOp(result) {
                    deleteMediaStore(call.argument("uri")!!)
                }
                "writeMediaStoreBytes" -> mediaStoreOp(result) {
                    writeMediaStoreBytes(
                        call.argument("uri")!!,
                        call.argument<ByteArray>("bytes")!!
                    )
                }
                "acquireMulticastLock" -> {
                    acquireMulticastLock()
                    result.success(true)
                }
                "releaseMulticastLock" -> {
                    releaseMulticastLock()
                    result.success(true)
                }
                // 划掉 App 进度快照：Dart 周期同步、划掉时同步 commit、
                // 启动时读取合并。见 ProgressSnapshotStore。
                "saveProgressSnapshot" -> {
                    @Suppress("UNCHECKED_CAST")
                    val snapshot = call.argument<Map<String, Any?>>("snapshot") ?: emptyMap()
                    ProgressSnapshotStore.save(
                        this, snapshot, call.argument<Boolean>("commit") ?: false
                    )
                    result.success(true)
                }
                "readProgressSnapshot" -> result.success(ProgressSnapshotStore.read(this))
                // Material You 动态取色种子：Android 12+ 返回系统强调色，
                // 低版本返回 null，Dart 侧回退谷歌蓝种子色。
                "dynamicColorSeed" -> result.success(dynamicColorSeed())
                "clearProgressSnapshot" -> {
                    ProgressSnapshotStore.clear(this)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun dynamicColorSeed(): Int? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null
        return try {
            getColor(android.R.color.system_accent1_600)
        } catch (t: Throwable) {
            null
        }
    }

    /**
     * 热启动「打开方式」：应用已在后台/前台时再打开一个文件，
     * singleTop 会把新 intent 送到这里，转发给 Dart 切换播放。
     */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        captureExternalIntent(intent, notifyDart = true)
    }

    /**
     * 解析 VIEW intent 为 Dart 可用的 map。不是外部打开（普通启动）返回 null。
     *
     * URI 授权：VIEW 带的 FLAG_GRANT_READ_URI_PERMISSION 只保证本次进程
     * 生命周期内可读；若对方给了 persistable 标志就持久化，重启后仍可读。
     * 没给持久化时也不强求——外部打开本就是一次性播放，进度不落库。
     */
    private fun captureExternalIntent(intent: Intent?, notifyDart: Boolean) {
        if (intent == null || intent.action != Intent.ACTION_VIEW) return
        val uri: Uri = intent.data ?: return
        if (intent.flags and Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION != 0) {
            try {
                contentResolver.takePersistableUriPermission(
                    uri, Intent.FLAG_GRANT_READ_URI_PERMISSION
                )
            } catch (_: SecurityException) {
                // 个别 ROM 拒绝持久化，本次会话内仍可读。
            }
        }
        io.execute {
            val parsed = parseExternalUri(uri, intent.type)
            main.post {
                if (notifyDart && channel != null) {
                    channel?.invokeMethod("onExternalIntent", parsed)
                } else {
                    pendingExternalIntent = parsed
                }
            }
        }
    }

    private fun parseExternalUri(uri: Uri, intentType: String?): Map<String, Any?> {
        var name: String? = null
        var size = 0L
        if (uri.scheme == "content") {
            try {
                contentResolver.query(
                    uri,
                    arrayOf(
                        android.provider.OpenableColumns.DISPLAY_NAME,
                        android.provider.OpenableColumns.SIZE
                    ),
                    null, null, null
                )?.use { c ->
                    if (c.moveToFirst()) {
                        val iName = c.getColumnIndex(android.provider.OpenableColumns.DISPLAY_NAME)
                        val iSize = c.getColumnIndex(android.provider.OpenableColumns.SIZE)
                        if (iName >= 0) name = c.getString(iName)
                        if (iSize >= 0 && !c.isNull(iSize)) size = c.getLong(iSize)
                    }
                }
            } catch (_: Throwable) {
                // 查询失败不阻塞播放，Dart 侧用 URI 末段兜底命名。
            }
            if (size <= 0L) {
                size = try {
                    statUri(uri.toString())
                } catch (_: Throwable) {
                    0L
                }
            }
        } else if (uri.scheme == "file") {
            val file = java.io.File(uri.path ?: "")
            name = file.name
            size = if (file.exists()) file.length() else 0L
        }
        val mime = intentType?.takeIf { it.isNotBlank() && it != "application/octet-stream" }
            ?: try {
                contentResolver.getType(uri)
            } catch (_: Throwable) {
                null
            }
        return mapOf(
            "uri" to uri.toString(),
            "name" to (name ?: uri.lastPathSegment ?: "外部文件"),
            "mime" to mime,
            "size" to size
        )
    }

    override fun onDestroy() {
        try {
            unregisterReceiver(pipReceiver)
        } catch (_: Throwable) {
            // 没注册上/已注销都不影响销毁。
        }
        // 划掉最近任务时 Activity 通常先于进程回收被销毁：把 Dart
        // 周期同步过来的进度快照同步落盘，下次启动合并进数据库。
        // 强行停止/系统直接杀进程时这里不保证执行，靠周期落盘兜底。
        ProgressSnapshotStore.commitCached(this)
        // 释放未归还的 fd 与线程池，避免 Activity 重建时泄漏。
        for (pfd in openFds.values) {
            try {
                pfd.close()
            } catch (_: Throwable) {
            }
        }
        openFds.clear()
        io.shutdown()
        readPool.shutdown()
        super.onDestroy()
    }

    private fun <T> runIo(result: MethodChannel.Result, block: () -> T) =
        runOn(io, result, block)

    /** 播放读专用线程池（bug 10），不与扫描/写操作排队。 */
    private fun <T> runRead(result: MethodChannel.Result, block: () -> T) =
        runOn(readPool, result, block)

    private fun <T> runOn(
        executor: ExecutorService,
        result: MethodChannel.Result,
        block: () -> T
    ) {
        executor.execute {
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
            // 读写一起申请：重命名/删除源文件、标签写回都需要可写授权。
            // 旧版本导入的目录只有只读授权，重新选同一文件夹即可升级。
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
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
        if (requestCode == REQ_MEDIA_CONSENT) {
            val result = pendingConsent
            val retry = pendingConsentRetry
            pendingConsent = null
            pendingConsentRetry = null
            if (result == null) return
            if (resultCode != Activity.RESULT_OK || retry == null) {
                // 用户拒绝授权：回 false，Dart 提示未做任何修改。
                result.success(false)
                return
            }
            runIo(result) { retry() }
            return
        }
        if (requestCode != REQ_PICK_TREE) return

        val result = pendingPick
        pendingPick = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result?.success(null)
            return
        }
        // 没有这步持久化授权，App 重启后同一棵树就读不了了。
        // 读写一起持久化；个别目录只给读时退回只读，别整棵树都丢。
        try {
            contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            )
        } catch (_: SecurityException) {
            try {
                contentResolver.takePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION
                )
            } catch (_: SecurityException) {
                // 个别 ROM 会拒绝，仍可本次会话内使用。
            }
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
        // 不 detachFd：所有权留在 pfd，releaseFd 时 close 才有效
        // （bug 11）。fd 号在 pfd 存活期间稳定，Dart/mpv 照常可用。
        val raw = pfd.fd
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

    // ---------------------------------------------------------------- 源文件操作

    /** 目录树是否有持久化可写授权（旧版只读导入的树为 false）。 */
    private fun treeHasWriteAccess(treeUri: String): Boolean {
        val target = Uri.parse(treeUri)
        return contentResolver.persistedUriPermissions.any { perm ->
            perm.isWritePermission &&
                (perm.uri == target ||
                    target.toString().startsWith(perm.uri.toString()))
        }
    }

    private fun documentUri(treeUri: String, documentId: String): Uri =
        DocumentsContract.buildDocumentUriUsingTree(Uri.parse(treeUri), documentId)

    /** 文档能力标志（COLUMN_FLAGS）：写=2、删除=4、重命名=64。 */
    private fun documentFlags(treeUri: String, documentId: String): Int {
        val uri = documentUri(treeUri, documentId)
        return try {
            contentResolver.query(
                uri,
                arrayOf(DocumentsContract.Document.COLUMN_FLAGS),
                null, null, null
            )?.use { c ->
                if (c.moveToFirst() && !c.isNull(0)) c.getInt(0) else 0
            } ?: 0
        } catch (_: Throwable) {
            0
        }
    }

    /** SAF 重命名，返回新 documentId（提供方 docId 含路径时会变）。 */
    private fun renameDocument(treeUri: String, documentId: String, newName: String): String {
        val uri = documentUri(treeUri, documentId)
        val newUri = DocumentsContract.renameDocument(contentResolver, uri, newName)
            ?: throw IllegalStateException("重命名失败：提供方未返回新文档")
        return try {
            DocumentsContract.getDocumentId(newUri) ?: documentId
        } catch (_: Throwable) {
            documentId
        }
    }

    private fun deleteDocument(treeUri: String, documentId: String): Boolean {
        return DocumentsContract.deleteDocument(
            contentResolver,
            documentUri(treeUri, documentId)
        )
    }

    /** 整体覆写 SAF 文档（标签写回）：模式 "wt" 先截断再写。 */
    private fun writeDocumentBytes(treeUri: String, documentId: String, bytes: ByteArray): Boolean {
        val uri = documentUri(treeUri, documentId)
        contentResolver.openOutputStream(uri, "wt")?.use { out ->
            out.write(bytes)
            out.flush()
        } ?: throw IllegalStateException("无法打开文档写入：$documentId")
        return true
    }

    /**
     * MediaStore 写/删操作的统一入口：先直接试（本应用创建的文件可直接改），
     * 被系统要求授权时弹同意窗（API 30+ createWrite/DeleteRequest，
     * API 29 RecoverableSecurityException），授权后重试一次。
     * 用户拒绝回 false；更低版本无授权通道，直接失败如实报错。
     */
    private fun mediaStoreOp(result: MethodChannel.Result, op: () -> Any?) {
        if (pendingConsent != null) {
            result.error("busy", "已有系统授权弹窗在等待结果", null)
            return
        }
        io.execute {
            try {
                val value = op()
                main.post { result.success(value) }
            } catch (e: RecoverableSecurityException) {
                // API 29：异常里带用户同意的 IntentSender。
                main.post {
                    pendingConsent = result
                    pendingConsentRetry = op
                    try {
                        startIntentSenderForResult(
                            e.userAction.actionIntent.intentSender,
                            REQ_MEDIA_CONSENT, null, 0, 0, 0
                        )
                    } catch (t: Throwable) {
                        pendingConsent = null
                        pendingConsentRetry = null
                        result.error("consent_failed", t.message ?: "无法弹出授权", null)
                    }
                }
            } catch (e: SecurityException) {
                // API 30+：非本应用媒体改/删抛 SecurityException，
                // 需要 createWriteRequest/createDeleteRequest 同意窗。
                // 这里拿不到目标 URI，靠 op 闭包重试——同意窗的 URI
                // 由调用方在抛出前登记（见 consentUri）。
                val uri = consentUri
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || uri == null) {
                    main.post {
                        result.error(
                            "permission",
                            "没有修改该文件的权限（系统未提供授权方式）",
                            null
                        )
                    }
                    return@execute
                }
                main.post {
                    pendingConsent = result
                    pendingConsentRetry = op
                    try {
                        val pending = if (consentIsDelete) {
                            MediaStore.createDeleteRequest(
                                contentResolver, listOf(uri)
                            )
                        } else {
                            MediaStore.createWriteRequest(
                                contentResolver, listOf(uri)
                            )
                        }
                        startIntentSenderForResult(
                            pending.intentSender, REQ_MEDIA_CONSENT, null, 0, 0, 0
                        )
                    } catch (t: Throwable) {
                        pendingConsent = null
                        pendingConsentRetry = null
                        result.error("consent_failed", t.message ?: "无法弹出授权", null)
                    }
                }
            } catch (t: Throwable) {
                main.post {
                    result.error("media_error", t.message ?: t.javaClass.simpleName, null)
                }
            }
        }
    }

    /** 当前 MediaStore 操作的目标 URI 与是否删除（同意窗构造用）。 */
    @Volatile
    private var consentUri: Uri? = null

    @Volatile
    private var consentIsDelete: Boolean = false

    private fun renameMediaStore(uriString: String, newName: String): Boolean {
        val uri = Uri.parse(uriString)
        consentUri = uri
        consentIsDelete = false
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, newName)
        }
        return contentResolver.update(uri, values, null, null) > 0
    }

    private fun deleteMediaStore(uriString: String): Boolean {
        val uri = Uri.parse(uriString)
        consentUri = uri
        consentIsDelete = true
        // API 30+ 删除非本应用媒体：createDeleteRequest 同意后系统
        // 已经把文件删了，重试时 delete 返回 0 也算成功——
        // 用「查不到这行」判定，而不是只看删除计数。
        val deleted = contentResolver.delete(uri, null, null)
        if (deleted > 0) return true
        val stillThere = try {
            contentResolver.query(uri, arrayOf("_id"), null, null, null)
                ?.use { it.moveToFirst() } ?: false
        } catch (_: Throwable) {
            false
        }
        return !stillThere
    }

    private fun writeMediaStoreBytes(uriString: String, bytes: ByteArray): Boolean {
        val uri = Uri.parse(uriString)
        consentUri = uri
        consentIsDelete = false
        contentResolver.openOutputStream(uri, "wt")?.use { out ->
            out.write(bytes)
            out.flush()
        } ?: throw IllegalStateException("无法打开媒体写入：$uriString")
        return true
    }

    // ---------------------------------------------------------------- 组播锁

    private fun acquireMulticastLock() {
        if (multicastLock?.isHeld == true) return
        val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE)
            as? WifiManager ?: return
        val lock = wifi.createMulticastLock("haze-dlna-discovery")
        lock.setReferenceCounted(false)
        lock.acquire()
        multicastLock = lock
    }

    private fun releaseMulticastLock() {
        try {
            if (multicastLock?.isHeld == true) multicastLock?.release()
        } catch (_: Throwable) {
            // 锁已失效不影响发现结果。
        }
        multicastLock = null
    }
}
