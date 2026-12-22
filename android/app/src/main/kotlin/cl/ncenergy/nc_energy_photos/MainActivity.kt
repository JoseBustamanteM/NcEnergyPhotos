package cl.ncenergy.nc_energy_photos

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

// FlutterFragmentActivity es requerido por local_auth (huella digital).
class MainActivity : FlutterFragmentActivity() {
    private var pending: MethodChannel.Result? = null
    private var receiver: BroadcastReceiver? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "nc/installer").setMethodCallHandler { call, result ->
            when (call.method) {
                "canInstall" -> result.success(canInstall())
                "openInstallSettings" -> {
                    openInstallSettings()
                    result.success(null)
                }
                "install" -> install(call.argument<String>("path")!!, result)
                else -> result.notImplemented()
            }
        }
    }

    private fun canInstall(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.O || packageManager.canRequestPackageInstalls()

    private fun openInstallSettings() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startActivity(
                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName"))
            )
        }
    }

    /**
     * Instala el APK con PackageInstaller. En Android 12+ pide que NO haga
     * falta confirmar: Android lo permite cuando esta app es la que instaló la
     * versión actual (desde la segunda actualización hecha por la propia app).
     * Si Android igual quiere confirmación, abre su ventana de "Actualizar".
     * Responde: "ok", "aborted" o lanza error con el mensaje.
     */
    private fun install(path: String, result: MethodChannel.Result) {
        // Un intento anterior sin respuesta (p. ej. ventana cerrada) se da por cancelado.
        reply("aborted", null)
        try {
            val installer = packageManager.packageInstaller
            val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
            params.setAppPackageName(packageName)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
            }
            val file = File(path)
            params.setSize(file.length())
            val id = installer.createSession(params)
            installer.openSession(id).use { session ->
                file.inputStream().use { input ->
                    session.openWrite("base.apk", 0, file.length()).use { out ->
                        input.copyTo(out)
                        session.fsync(out)
                    }
                }
                val action = "$packageName.INSTALL_STATUS"
                registerStatusReceiver(action)
                pending = result
                val intent = Intent(action).setPackage(packageName)
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                    (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0)
                session.commit(PendingIntent.getBroadcast(this, id, intent, flags).intentSender)
            }
        } catch (e: Exception) {
            pending = null
            unregisterStatusReceiver()
            result.error("install", e.message ?: e.toString(), null)
        }
    }

    private fun registerStatusReceiver(action: String) {
        unregisterStatusReceiver()
        val r = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
                when (status) {
                    PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                        @Suppress("DEPRECATION")
                        val confirm = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                        } else {
                            intent.getParcelableExtra(Intent.EXTRA_INTENT)
                        }
                        if (confirm != null) startActivity(confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    }
                    PackageInstaller.STATUS_SUCCESS -> reply("ok", null)
                    PackageInstaller.STATUS_FAILURE_ABORTED -> reply("aborted", null)
                    else -> reply(null, intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE) ?: "Error $status")
                }
            }
        }
        val filter = IntentFilter(action)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(r, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(r, filter)
        }
        receiver = r
    }

    private fun reply(value: String?, error: String?) {
        val r = pending ?: return
        pending = null
        unregisterStatusReceiver()
        if (error != null) r.error("install", error, null) else r.success(value)
    }

    private fun unregisterStatusReceiver() {
        receiver?.let { runCatching { unregisterReceiver(it) } }
        receiver = null
    }

    override fun onDestroy() {
        unregisterStatusReceiver()
        super.onDestroy()
    }
}
