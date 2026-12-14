package cn.neighborsend.neighbor_send

import android.app.Activity
import android.os.Build
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.Locale
import java.util.UUID
import java.util.concurrent.Executors

/** Lists launchable user apps only; does not request QUERY_ALL_PACKAGES. */
class InstalledAppSharing(private val activity: Activity) {
    private val worker = Executors.newSingleThreadExecutor()
    private val pm get() = activity.packageManager
    private fun visibleApps(): List<ApplicationInfo> {
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        @Suppress("DEPRECATION")
        return pm.queryIntentActivities(intent, 0).map { it.activityInfo.applicationInfo }
            .distinctBy { it.packageName }
            .filter { it.flags and (ApplicationInfo.FLAG_SYSTEM or ApplicationInfo.FLAG_UPDATED_SYSTEM_APP) == 0 }
    }
    private fun packageInfo(name: String): PackageInfo {
        @Suppress("DEPRECATION")
        return pm.getPackageInfo(name, 0)
    }
    @Suppress("DEPRECATION")
    private fun versionCode(info: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()
    private fun apks(app: ApplicationInfo): List<File> =
        listOf(File(app.sourceDir)) + (app.splitSourceDirs ?: emptyArray()).sorted().map { File(it) }
    private fun safe(value: String, max: Int) = value.replace(Regex("[^\\p{L}\\p{N}._-]"), "_").take(max).ifEmpty { "app" }
    private fun icon(app: ApplicationInfo): ByteArray? = try {
        val drawable = app.loadIcon(pm)
        val bitmap = Bitmap.createBitmap(64, 64, Bitmap.Config.ARGB_8888)
        drawable.setBounds(0, 0, 64, 64)
        drawable.draw(Canvas(bitmap))
        val output = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.PNG, 100, output)
        bitmap.recycle()
        output.toByteArray()
    } catch (_: Exception) { null }
    fun handle(call: String, arguments: Any?, result: MethodChannel.Result) {
        if (call != "list" && call != "prepare") { result.notImplemented(); return }
        worker.execute {
            try {
                val value: Any = if (call == "list") {
                    visibleApps().map { app ->
                        val info = packageInfo(app.packageName)
                        val files = apks(app)
                        mapOf("package" to app.packageName, "name" to app.loadLabel(pm).toString(),
                            "version" to (info.versionName ?: versionCode(info).toString()),
                            "bytes" to files.sumOf { it.length() }, "split" to (files.size > 1),
                            "readable" to files.all { it.isFile && it.canRead() }, "icon" to icon(app))
                    }.sortedBy { (it["name"] as String).lowercase(Locale.getDefault()) }
                } else {
                    val name = arguments as? String ?: error("未指定应用")
                    val app = visibleApps().firstOrNull { it.packageName == name } ?: error("应用已卸载、不可见或不支持分享")
                    val info = packageInfo(name)
                    val files = apks(app)
                    require(files.all { it.isFile && it.canRead() }) { "系统不允许读取该应用的安装包" }
                    val directory = File(activity.filesDir, "shared-apps/${UUID.randomUUID()}")
                    require(directory.mkdirs()) { "无法创建安装包目录，请检查剩余空间" }
                    val label = app.loadLabel(pm).toString()
                    val version = info.versionName ?: versionCode(info).toString()
                    val extension = if (files.size == 1) ".apk" else "_完整分包.zip"
                    val target = File(directory, "${safe(label, 24)}_${safe(version, 16)}$extension")
                    try {
                        AppArchiveWriter.write(target, files, """
                            应用：$label
                            包名：$name
                            版本：$version
                            此ZIP包含原始基础APK和全部已安装的附加APK，未修改签名，不包含登录状态、聊天记录或其他应用数据。
                            请使用支持分包APK的安装工具一次选择并安装全部APK；不能只安装base.apk。
                            此包按发送手机已安装的配置提取，能否安装取决于接收手机的Android版本、CPU架构等条件。
                            Windows、Mac只能保存该安卓安装包，不能作为本机应用直接运行。
                        """.trimIndent())
                        val after = packageInfo(name)
                        require(versionCode(after) == versionCode(info) && after.lastUpdateTime == info.lastUpdateTime) { "应用在准备期间发生更新，请重新选择" }
                        mapOf("path" to target.absolutePath, "split" to (files.size > 1))
                    } catch (e: Exception) { directory.deleteRecursively(); throw e }
                }
                activity.runOnUiThread { result.success(value) }
            } catch (e: Exception) {
                activity.runOnUiThread { result.error("APP_SHARE", e.message ?: "无法准备应用安装包", null) }
            }
        }
    }
    fun close() { worker.shutdown() }
}
