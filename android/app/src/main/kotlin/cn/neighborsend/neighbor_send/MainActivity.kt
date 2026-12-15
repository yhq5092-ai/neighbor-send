package cn.neighborsend.neighbor_send

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.wifi.WifiManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private var appSharing: InstalledAppSharing? = null
    private var multicastLock: WifiManager.MulticastLock? = null
    private var exportResult: MethodChannel.Result? = null
    private var exportFile: File? = null
    private val exporter = Executors.newSingleThreadExecutor()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        try {
            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            multicastLock = wifi.createMulticastLock("neighbor-send-discovery").apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (_: Exception) { /* Manual IP connection remains available. */ }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "neighbor_send/device")
            .setMethodCallHandler { call, result ->
                if (call.method == "name") result.success("${android.os.Build.MANUFACTURER} ${android.os.Build.MODEL}")
                else result.notImplemented()
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "neighbor_send/install")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "canInstall" -> result.success(packageManager.canRequestPackageInstalls())
                        "openSettings" -> {
                            startActivity(Intent(android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                android.net.Uri.parse("package:$packageName")))
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("INSTALL_PERMISSION", "无法打开安装权限设置，请在系统设置中允许邻传安装应用，或先导出 APK：${e.message}", null)
                }
            }
        appSharing = InstalledAppSharing(this)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "neighbor_send/apps")
            .setMethodCallHandler { call, result -> appSharing!!.handle(call.method, call.arguments, result) }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "neighbor_send/background")
            .setMethodCallHandler { call, result ->
                if (call.method != "setActive") { result.notImplemented() }
                else {
                    try {
                        val service = Intent(this, TransferService::class.java)
                        if (call.arguments == true) {
                            if (android.os.Build.VERSION.SDK_INT >= 33 && checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
                                requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 53319)
                            }
                            startForegroundService(service)
                        } else { stopService(service) }
                        result.success(null)
                    } catch (e: Exception) { result.error("BACKGROUND", "无法启用后台传输：${e.message}", null) }
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "neighbor_send/files")
            .setMethodCallHandler { call, result ->
                if (call.method != "export") {
                    result.notImplemented()
                } else if (exportResult != null) {
                    result.error("BUSY", "另一个导出操作尚未结束", null)
                } else {
                    try {
                        val path = call.argument<String>("path") ?: error("文件路径为空")
                        val source = File(path).canonicalFile
                        val appRoot = File(applicationInfo.dataDir).canonicalPath + File.separator
                        require(source.path.startsWith(appRoot) && source.isFile) { "文件不存在或不在应用目录内" }
                        exportResult = result
                        exportFile = source
                        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "application/octet-stream"
                            putExtra(Intent.EXTRA_TITLE, source.name)
                        }
                        startActivityForResult(intent, 4127)
                    } catch (e: Exception) {
                        exportResult = null
                        exportFile = null
                        result.error("EXPORT", e.message, null)
                    }
                }
            }
    }

    @Deprecated("Activity callback retained for SAF document export")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != 4127) return
        val result = exportResult ?: return
        val source = exportFile
        exportResult = null
        exportFile = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null || source == null) {
            result.success(false)
            return
        }
        exporter.execute {
            try {
                contentResolver.openOutputStream(uri, "w").use { output ->
                    requireNotNull(output) { "无法写入所选位置" }
                    source.inputStream().use { input -> input.copyTo(output, 64 * 1024) }
                }
                runOnUiThread { result.success(true) }
            } catch (e: Exception) {
                runOnUiThread { result.error("EXPORT", "导出失败：${e.message}", null) }
            }
        }
    }

    override fun onDestroy() {
        stopService(Intent(this, TransferService::class.java))
        multicastLock?.let { if (it.isHeld) it.release() }
        exportResult?.error("CLOSED", "应用已关闭，请重新导出", null)
        exportResult = null
        exporter.shutdown()
        appSharing?.close()
        super.onDestroy()
    }
}
