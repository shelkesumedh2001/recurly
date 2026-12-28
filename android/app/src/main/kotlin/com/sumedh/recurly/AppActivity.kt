package com.sumedh.recurly

import android.content.ComponentName
import android.content.pm.PackageManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * The app's only screen. Launchers open it through one of the aliases in the
 * manifest, one per app icon; exactly one alias is enabled at a time.
 */
class AppActivity : FlutterActivity() {

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getIcon" -> result.success(currentIcon())
                    "setIcon" -> {
                        val icon = call.arguments as? String
                        if (icon == null || icon !in ALIASES) {
                            result.error("unknown_icon", "No icon named $icon", null)
                        } else {
                            try {
                                setIcon(icon)
                                result.success(null)
                            } catch (e: Exception) {
                                result.error("switch_failed", e.message, null)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun component(icon: String) =
        ComponentName(packageName, ALIASES.getValue(icon))

    private fun currentIcon(): String =
        ALIASES.keys.firstOrNull {
            it != DEFAULT_ICON &&
                packageManager.getComponentEnabledSetting(component(it)) ==
                PackageManager.COMPONENT_ENABLED_STATE_ENABLED
        } ?: DEFAULT_ICON

    private fun setIcon(icon: String) {
        // Enable the new icon before disabling the old one, so the app is
        // never left without a way to open it.
        setEnabled(icon, PackageManager.COMPONENT_ENABLED_STATE_ENABLED)
        ALIASES.keys.filter { it != icon }.forEach {
            setEnabled(it, PackageManager.COMPONENT_ENABLED_STATE_DISABLED)
        }
    }

    private fun setEnabled(icon: String, state: Int) {
        packageManager.setComponentEnabledSetting(
            component(icon),
            state,
            PackageManager.DONT_KILL_APP,
        )
    }

    private companion object {
        const val CHANNEL = "monthglass/app_icon"
        const val DEFAULT_ICON = "hourglass"

        // Alias names are permanent: launchers store them for icons placed on
        // the home screen, and Android stores the user's choice against them.
        val ALIASES = mapOf(
            "hourglass" to "com.sumedh.recurly.MainActivity",
            "calendar" to "com.sumedh.recurly.CalendarIcon",
        )
    }
}
