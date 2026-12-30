package com.sumedh.recurly

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.drawable.Icon
import android.os.Build
import android.os.Bundle
import android.util.Log
import android.util.SizeF
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetPlugin
import es.antonborri.home_widget.HomeWidgetProvider
import java.util.Calendar
import kotlin.math.min
import kotlin.math.sqrt

/** Draws one kind of widget, sized and coloured for where it is placed. */
abstract class MonthglassWidgetProvider(private val kind: WidgetKind) : HomeWidgetProvider() {

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        val schedule = WidgetSchedule.read(widgetData)
        for (id in appWidgetIds) {
            try {
                val options = appWidgetManager.getAppWidgetOptions(id)
                appWidgetManager.updateAppWidget(id, views(context, schedule, options))
            } catch (e: Exception) {
                Log.e("MonthglassWidget", "Could not draw widget $id", e)
            }
        }
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) {
        onUpdate(context, appWidgetManager, intArrayOf(appWidgetId), HomeWidgetPlugin.getData(context))
    }

    private fun views(context: Context, schedule: WidgetSchedule?, options: Bundle): RemoteViews {
        val minW = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH).orElse(250)
        val minH = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT).orElse(110)
        val maxW = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH).orElse(minW)
        val maxH = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT).orElse(minH)
        val portrait = SizeF(minW.toFloat(), maxH.toFloat())
        val landscape = SizeF(maxW.toFloat(), minH.toFloat())

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            @Suppress("DEPRECATION")
            val sizes = options
                .getParcelableArrayList<SizeF>(AppWidgetManager.OPTION_APPWIDGET_SIZES)
                ?.filter { it.width > 0 && it.height > 0 }
                ?.distinct()?.take(4)
                ?.ifEmpty { null } ?: listOf(portrait)
            val drawn = drawnSizes(sizes)
            return RemoteViews(drawn.associateWith { view(context, schedule, it, drawn.size) })
        }
        if (portrait == landscape) return view(context, schedule, portrait, 1)
        return RemoteViews(
            view(context, schedule, landscape, 2),
            view(context, schedule, portrait, 2),
        )
    }

    /**
     * The sizes to draw for, of which Android shows the largest that fits.
     *
     * The launcher of OnePlus, OPPO and realme trims widgets to line up with
     * the app icons beside them, those of one row once they were resized, but
     * reports the full size: there a lower version is needed too.
     */
    private fun drawnSizes(reported: List<SizeF>): List<SizeF> {
        if (Build.MANUFACTURER.lowercase() !in TRIMMING_MAKERS) return reported
        return reported.flatMap {
            val trimmed = it.height - ICON_LABEL
            if (trimmed < LOWEST) listOf(it) else listOf(it, SizeF(it.width, trimmed))
        }.distinct()
    }

    private fun view(
        context: Context,
        schedule: WidgetSchedule?,
        size: SizeF,
        sizeCount: Int,
    ): RemoteViews {
        val night = context.resources.configuration.uiMode and
            Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
        val light = schedule?.light ?: DEFAULT_LIGHT
        val dark = schedule?.dark ?: DEFAULT_DARK
        // From Android 12 a widget can carry both and follow the system switch.
        val both = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            light.background != dark.background

        val scale = scaleFor(context, size, sizeCount * if (both) 2 else 1)
        fun painter(palette: WidgetSchedule.Palette) = WidgetPainter(
            context, schedule, Calendar.getInstance(), palette,
        )
        fun icon(palette: WidgetSchedule.Palette) = Icon.createWithBitmap(
            painter(palette).paint(kind, size.width, size.height, scale),
        )

        return RemoteViews(context.packageName, R.layout.monthglass_widget).apply {
            if (both) {
                setColorInt(
                    R.id.widget_background, "setColorFilter", light.background, dark.background,
                )
                setIcon(R.id.widget_image, "setImageIcon", icon(light), icon(dark))
            } else {
                val palette = if (night) dark else light
                setInt(R.id.widget_background, "setColorFilter", palette.background)
                setImageViewIcon(R.id.widget_image, icon(palette))
            }
            setContentDescription(R.id.widget_image, painter(light).description())
            setOnClickPendingIntent(R.id.widget_image, openApp(context))
        }
    }

    /** Full sharpness, unless that would pass the system's widget memory limit. */
    private fun scaleFor(context: Context, size: SizeF, bitmaps: Int): Float {
        val metrics = context.resources.displayMetrics
        val allowed = metrics.widthPixels.toFloat() * metrics.heightPixels * 1.2f / bitmaps
        val wanted = size.width * size.height * metrics.density * metrics.density
        return metrics.density * min(1f, sqrt(allowed / wanted))
    }

    /** Names the activity itself: launcher aliases change with the app icon. */
    private fun openApp(context: Context): PendingIntent = PendingIntent.getActivity(
        context,
        0,
        Intent(context, AppActivity::class.java)
            .setAction(Intent.ACTION_MAIN)
            .addCategory(Intent.CATEGORY_LAUNCHER)
            .setFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    private fun Int.orElse(fallback: Int) = if (this > 0) this else fallback

    private companion object {
        val TRIMMING_MAKERS = setOf("oneplus", "oppo", "realme")

        /** In dp: what those launchers take off, plus a little. */
        const val ICON_LABEL = 66f

        /** In dp: the lowest widget there is something to draw for. */
        const val LOWEST = 36f

        // Until the app has been opened once and sent its theme.
        val DEFAULT_LIGHT = WidgetSchedule.Palette(
            Color.parseColor("#FBF6EC"), Color.parseColor("#0B2625"),
            Color.parseColor("#6F7F7C"), Color.parseColor("#F5B133"),
        )
        val DEFAULT_DARK = WidgetSchedule.Palette(
            Color.parseColor("#0C2F2E"), Color.parseColor("#FBF3E4"),
            Color.parseColor("#9DB5AF"), Color.parseColor("#F5B133"),
        )
    }
}

/** Keeps its old name: widgets placed before 1.1.0 are tied to it. */
class SubscriptionWidgetProvider : MonthglassWidgetProvider(WidgetKind.NEXT_BILLS)

class HourglassWidgetProvider : MonthglassWidgetProvider(WidgetKind.HOURGLASS)

class MonthWidgetProvider : MonthglassWidgetProvider(WidgetKind.MONTH)
