package rw.flipper

import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.drawable.Icon
import android.nfc.NfcAdapter
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    private var shortcutsChannel: MethodChannel? = null
    private var deviceEnvChannel: MethodChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // Joining the running engine is no cold start: Dart read its cold
        // shortcut page long ago, so this one goes the warm way.
        val warm = ProcessFlutterEngine.isDartRunning
        // Read first: super.onCreate resets it from a saved state that never
        // holds it for an engine this activity didn't build.
        val handlesBack = ProcessFlutterEngine.frameworkHandlesBack
        if (!warm) captureColdStartShortcut(intent)
        super.onCreate(savedInstanceState)
        if (warm) {
            setFrameworkHandlesBack(handlesBack)
            // A recreated activity carries the intent Dart already handled.
            if (savedInstanceState == null) dispatchWarmShortcut(intent)
        }
    }

    // One engine, one main() and one Ditto store per process: see
    // ProcessFlutterEngine. The engine is not destroyed with this activity.
    override fun provideFlutterEngine(context: Context): FlutterEngine =
        ProcessFlutterEngine.obtain(context, flutterEngineFlags)

    // A newer MainActivity took the engine. This one could only show a blank
    // view now, so it leaves the back stack.
    override fun detachFromFlutterEngine() {
        super.detachFromFlutterEngine()
        finish()
    }

    override fun setFrameworkHandlesBack(frameworkHandlesBack: Boolean) {
        ProcessFlutterEngine.frameworkHandlesBack = frameworkHandlesBack
        super.setFrameworkHandlesBack(frameworkHandlesBack)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        // The engine outlives this activity: drop the handlers that hold it.
        deviceEnvChannel?.setMethodCallHandler(null)
        deviceEnvChannel = null
        shortcutsChannel?.setMethodCallHandler(null)
        shortcutsChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        dispatchWarmShortcut(intent)
    }

    override fun onDestroy() {
        // The Hand over screen clears it too; never leave a code answering
        // after the app is gone.
        HandoverHce.clear()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Driver handover by tap: the Hand over screen hands its payload to
        // HandoverHceService while it is open.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, HANDOVER_HCE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "ready" -> result.success(handoverHceReady())
                    "show" -> {
                        val payload = call.argument<String>("payload")
                        val validUntil = call.argument<Number>("validUntil")?.toLong()
                        if (payload == null || validUntil == null) {
                            result.error("bad_args", "payload and validUntil", null)
                            return@setMethodCallHandler
                        }
                        HandoverHce.show(payload, validUntil - System.currentTimeMillis())
                        result.success(null)
                    }
                    "clear" -> {
                        HandoverHce.clear()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        // Raw signals of an automated test device (Play's pre-launch robots,
        // Firebase Test Lab, device farms). Dart decides, and keeps those
        // devices out of analytics.
        deviceEnvChannel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DEVICE_ENV_CHANNEL).also {
                it.setMethodCallHandler { call, result ->
                    when (call.method) {
                        "environment" -> result.success(deviceEnvironment())
                        else -> result.notImplemented()
                    }
                }
            }
        shortcutsChannel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).also { channel ->
                channel.setMethodCallHandler { call, result ->
                    when (call.method) {
                        "isPinShortcutSupported" -> {
                            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
                                result.success(false)
                                return@setMethodCallHandler
                            }
                            val sm = getSystemService(ShortcutManager::class.java)
                            result.success(sm?.isRequestPinShortcutSupported == true)
                        }

                        "consumePendingShortcutPage" -> {
                            result.success(MainActivity.peekAndConsumeColdShortcutPage())
                        }

                        "requestPinShortcut" -> {
                            val id = call.argument<String>("id")
                            val label = call.argument<String>("label")
                            val page = call.argument<String>("page")
                            if (id == null || label == null || page == null) {
                                result.error("bad_args", "missing fields", null)
                                return@setMethodCallHandler
                            }
                            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
                                result.success(
                                    mapOf("ok" to false, "reason" to "android_o_required"),
                                )
                                return@setMethodCallHandler
                            }
                            val sm = getSystemService(ShortcutManager::class.java)
                            if (sm == null || !sm.isRequestPinShortcutSupported) {
                                result.success(
                                    mapOf("ok" to false, "reason" to "launcher_unsupported"),
                                )
                                return@setMethodCallHandler
                            }

                            val launchIntent =
                                Intent(this@MainActivity, MainActivity::class.java).apply {
                                    action = Intent.ACTION_MAIN
                                    addCategory(Intent.CATEGORY_DEFAULT)
                                    flags =
                                        Intent.FLAG_ACTIVITY_NEW_TASK or
                                            Intent.FLAG_ACTIVITY_CLEAR_TOP or
                                            Intent.FLAG_ACTIVITY_SINGLE_TOP
                                    putExtra(EXTRA_SHORTCUT_PAGE, page)
                                }

                            val shortcut =
                                ShortcutInfo.Builder(applicationContext, id)
                                    .setShortLabel(label)
                                    .setLongLabel(label)
                                    .setIcon(
                                        Icon.createWithResource(
                                            applicationContext,
                                            R.mipmap.launcher_icon,
                                        ),
                                    )
                                    .setIntent(launchIntent)
                                    .build()

                            try {
                                sm.requestPinShortcut(shortcut, null)
                                result.success(mapOf("ok" to true))
                            } catch (e: Exception) {
                                result.success(
                                    mapOf(
                                        "ok" to false,
                                        "reason" to (e.message ?: "shortcut_failed"),
                                    ),
                                )
                            }
                        }

                        else -> result.notImplemented()
                    }
                }
            }
    }

    private fun handoverHceReady(): Boolean = try {
        packageManager.hasSystemFeature(PackageManager.FEATURE_NFC_HOST_CARD_EMULATION) &&
            NfcAdapter.getDefaultAdapter(this)?.isEnabled == true
    } catch (e: Exception) {
        false
    }

    private fun deviceEnvironment(): Map<String, Any?> {
        fun read(block: () -> Any?): Any? = try {
            block()
        } catch (e: Exception) {
            null
        }
        return mapOf(
            "testLabSystem" to read { Settings.System.getString(contentResolver, TEST_LAB_KEY) },
            "testLabGlobal" to read { Settings.Global.getString(contentResolver, TEST_LAB_KEY) },
            "testHarness" to read {
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
                    ActivityManager.isRunningInUserTestHarness()
            },
            "monkey" to read { ActivityManager.isUserAMonkey() },
            "adbEnabled" to read {
                Settings.Global.getInt(contentResolver, Settings.Global.ADB_ENABLED, 0) == 1
            },
            "installer" to read {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    packageManager.getInstallSourceInfo(packageName).installingPackageName
                } else {
                    @Suppress("DEPRECATION")
                    packageManager.getInstallerPackageName(packageName)
                }
            },
        )
    }

    private fun captureColdStartShortcut(intent: Intent?) {
        val page = intent?.getStringExtra(EXTRA_SHORTCUT_PAGE) ?: return
        MainActivity.storeColdShortcutPage(page)
    }

    private fun dispatchWarmShortcut(intent: Intent?) {
        val page = intent?.getStringExtra(EXTRA_SHORTCUT_PAGE) ?: return
        shortcutsChannel?.invokeMethod(
            "onShortcutLaunched",
            mapOf("page" to page),
        )
    }

    companion object {
        private const val CHANNEL = "rw.flipper/app_shortcuts"
        private const val DEVICE_ENV_CHANNEL = "rw.flipper/device_env"
        private const val HANDOVER_HCE_CHANNEL = "rw.flipper/handover_hce"
        private const val TEST_LAB_KEY = "firebase.test.lab"
        private const val EXTRA_SHORTCUT_PAGE = "shortcut_page"

        @Volatile
        private var coldShortcutPagePending: String? = null

        fun peekAndConsumeColdShortcutPage(): String? {
            val page = coldShortcutPagePending
            coldShortcutPagePending = null
            return page
        }

        fun storeColdShortcutPage(page: String) {
            coldShortcutPagePending = page
        }
    }
}
