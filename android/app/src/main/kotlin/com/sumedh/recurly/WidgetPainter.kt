package com.sumedh.recurly

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import android.text.TextPaint
import android.text.TextUtils
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Locale
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

enum class WidgetKind { HOURGLASS, NEXT_BILLS, MONTH }

/**
 * Draws a widget at an exact size in dp, except for the card behind it. The
 * hourglass fills with real numbers and the month is a dense grid, neither of
 * which the views allowed in a widget can show.
 */
class WidgetPainter(
    private val context: Context,
    private val schedule: WidgetSchedule?,
    private val today: Calendar,
    private val palette: WidgetSchedule.Palette,
) {
    private lateinit var canvas: Canvas

    private val day = schedule?.day(today)
    private val upcoming = schedule?.upcoming(today).orEmpty()

    private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val text = TextPaint(
        Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG or Paint.LINEAR_TEXT_FLAG,
    )
    private val faint = blend(palette.subtext, palette.background, 0.2f)
    private val onAccent =
        if (luminance(palette.accent) > 0.36f) Color.rgb(16, 22, 22) else Color.WHITE

    fun paint(kind: WidgetKind, width: Float, height: Float, scale: Float): Bitmap {
        val bitmap = Bitmap.createBitmap(
            max(1, (width * scale).roundToInt()),
            max(1, (height * scale).roundToInt()),
            Bitmap.Config.ARGB_8888,
        )
        canvas = Canvas(bitmap)
        canvas.scale(scale, scale)
        when {
            day == null -> message(
                width, height,
                if (schedule == null) "Open Monthglass to set up this widget"
                else "Open Monthglass to refresh",
            )
            upcoming.isEmpty() && !day.hasBills ->
                message(width, height, NO_BILLS)
            kind == WidgetKind.HOURGLASS -> hourglassWidget(width, height)
            kind == WidgetKind.NEXT_BILLS -> nextBillsWidget(width, height)
            else -> monthWidget(width, height)
        }
        return bitmap
    }

    /** What a screen reader says for the whole widget. */
    fun description(): String {
        val today = day ?: return "Monthglass"
        if (upcoming.isEmpty() && !today.hasBills) return "Monthglass. $NO_BILLS"
        val next = upcoming.firstOrNull()
            ?.let { ". Next: ${it.name}, ${whenText(it)}, ${it.amount}" }
            .orEmpty()
        return "Monthglass. ${today.left} left to pay this month$next"
    }

    // ---- Widgets ----

    private fun hourglassWidget(w: Float, h: Float) {
        val day = day!!
        val pad = min(16f, min(w, h) * 0.12f)
        if (w > h * 1.45f) {
            // Wide or one row high: glass on the left, words beside it.
            val side = min(16f, h * 0.3f)
            val glass = min(min(h - pad * 2, 110f), w * 0.36f)
            drawGlass(side - glass * 0.05f, (h - glass) / 2, glass, day.level)
            val x = side + glass * 0.75f + 12f
            if (h < LOW) leftText(x, h / 2 - 1f, w - x - side, 18f, 11f, 14.5f)
            else leftText(x, h / 2 + 2f, w - x - side, min(30f, h * 0.3f))
            return
        }
        val small = 12.5f
        // Next to the month's name.
        val cornerGlass = (w - pad * 2 - 36f) / GLASS_WIDTH
        val tall = h - pad * 2 - min(28f, w * 0.17f) - small - 14f > cornerGlass * 1.25f
        val big = min(if (tall) 40f else 28f, w * 0.17f)
        val room = h - pad * 2 - big - small - 14f
        if (tall) {
            // Below the month's name, as large as the width allows.
            val top = pad + 22f
            val glass = min(room - 22f, (w - pad * 2) / GLASS_WIDTH)
            drawGlass(w / 2 - glass * 0.4f, top + (room - 22f - glass) / 2, glass, day.level)
        } else {
            val glass = min(room, cornerGlass)
            drawGlass(pad - glass * 0.05f, pad, glass, day.level)
        }
        label(
            SimpleDateFormat("MMM", Locale.ENGLISH).format(today.time),
            w - pad, pad + 12f, 13f, palette.subtext, medium, Paint.Align.RIGHT,
        )
        leftText(pad, h - pad - small - 5f, w - pad * 2, big)
    }

    /** "$73.49 / left of $100.47", with the big line's baseline at [y]. */
    private fun leftText(
        x: Float,
        y: Float,
        maxWidth: Float,
        size: Float,
        small: Float = 12.5f,
        lineHeight: Float = 17f,
    ) {
        val day = day!!
        label(day.left, x, y, size, palette.text, bold, maxWidth = maxWidth, shrink = true)
        label(
            if (day.hasBills) "left of ${day.total}" else "due this month",
            x, y + lineHeight, small, palette.subtext, maxWidth = maxWidth, shrink = true,
        )
    }

    private fun nextBillsWidget(w: Float, h: Float) {
        val day = day!!
        val pad = 16f
        if (w >= 290f && h >= 100f) {
            val month = "left this month"
            val paid = "${day.paid} paid"
            val glass = min(h - pad * 2 - 60f, 78f)
            if (glass >= 34f) {
                drawGlass(pad - glass * 0.06f, pad, glass, day.level)
            }
            // Only as wide as its words: the names of the bills need the rest.
            val words = max(measure(day.left, 22f, bold), measure(paid, 11.5f, regular))
            val column = min(max(words, measure(month, 11.5f, regular)), 104f)
            val bottom = h - pad
            label(day.left, pad, bottom - 34f, 22f, palette.text, bold, maxWidth = column, shrink = true)
            label(month, pad, bottom - 17f, 11.5f, palette.subtext, maxWidth = column, shrink = true)
            label(paid, pad, bottom - 1f, 11.5f, palette.subtext, maxWidth = column, shrink = true)
            val divider = pad + column + 10f
            fill.color = faint
            canvas.drawRect(divider, pad, divider + 1f, h - pad, fill)
            billList(divider + 15f, pad - 4f, w - pad, h - pad + 4f)
            return
        }
        // Narrow: the glass becomes a header above the list. One low row has
        // space for the header only, or the first bill beside it.
        val header = 38f
        val top = min(pad - 2f, (h - header) / 2)
        val below = h - header - pad * 2 >= 36f
        val beside = !below && w >= 240f
        val right = if (beside) w * 0.52f else w - pad
        drawGlass(pad, top, header, day.level)
        val x = pad + header * 0.8f + 10f
        label(day.left, x, top + 18f, 19f, palette.text, bold, maxWidth = right - x, shrink = true)
        label("left this month", x, top + 34f, 11.5f, palette.subtext, maxWidth = right - x, shrink = true)
        if (beside) {
            billList(right + 12f, 2f, w - pad, h - 2f)
        } else if (below) {
            billList(pad, pad + header + 6f, w - pad, h - pad + 4f)
        }
    }

    private fun billList(left: Float, top: Float, right: Float, bottom: Float) {
        val rows = min(((bottom - top) / 40f).toInt().coerceIn(1, 6), max(1, upcoming.size))
        val rowHeight = min((bottom - top) / rows, 54f)
        val offset = ((bottom - top) - rowHeight * rows) / 2
        upcoming.take(rows).forEachIndexed { i, bill ->
            val centre = top + offset + rowHeight * (i + 0.5f)
            val radius = min(15f, rowHeight * 0.36f)
            badge(bill, left + radius, centre, radius)
            val x = left + radius * 2 + 10f
            val amount = min(measure(bill.amount, 14f, medium), (right - x) * 0.5f)
            label(bill.amount, right, centre + 5f, 14f, palette.text, medium, Paint.Align.RIGHT, amount, shrink = true)
            val room = right - x - amount - 8f
            label(bill.name, x, centre - 2f, 14f, palette.text, medium, maxWidth = room)
            label(whenText(bill), x, centre + 13.5f, 11.5f, palette.subtext, maxWidth = room, shrink = true)
        }
        if (upcoming.isEmpty()) {
            label("Nothing else due", left, (top + bottom) / 2 + 5f, 13f, palette.subtext)
        }
    }

    private fun monthWidget(w: Float, h: Float) {
        val day = day!!
        val pad = 16f
        val next = upcoming.firstOrNull()
        val footer = if (next != null && h >= 200f) 34f else 0f

        val leftLabel = "${day.left} left"
        val leftWidth = min(measure(leftLabel, 14f, medium), (w - pad * 2) * 0.55f)
        label(leftLabel, w - pad, pad + 14f, 14f, palette.text, medium, Paint.Align.RIGHT, leftWidth, shrink = true)
        label(
            SimpleDateFormat("MMMM", Locale.ENGLISH).format(today.time),
            pad, pad + 14f, 17f, palette.text, bold,
            maxWidth = w - pad * 2 - leftWidth - 8f, shrink = true,
        )

        val first = (today.clone() as Calendar).apply { set(Calendar.DAY_OF_MONTH, 1) }
        val firstWeekday = Calendar.getInstance().firstDayOfWeek
        val lead = (first.get(Calendar.DAY_OF_WEEK) - firstWeekday + 7) % 7
        val length = today.getActualMaximum(Calendar.DAY_OF_MONTH)
        val weeks = (lead + length + 6) / 7

        val top = pad + 24f
        val bottom = h - pad - footer
        val cellWidth = (w - pad * 2) / 7
        val cellHeight = (bottom - top) / (weeks + 0.8f)
        val radius = min(min(cellWidth, cellHeight) * 0.46f, 17f)
        val size = min(13.5f, radius * 1.05f)

        val names = arrayOf("S", "M", "T", "W", "T", "F", "S")
        for (i in 0 until 7) {
            label(
                names[(firstWeekday - 1 + i) % 7],
                pad + cellWidth * (i + 0.5f), top + cellHeight * 0.4f + size * 0.35f,
                size * 0.82f, palette.subtext, medium, Paint.Align.CENTER,
            )
        }

        val billDays = schedule!!.billDays(today)
        val now = today.get(Calendar.DAY_OF_MONTH)
        for (date in 1..length) {
            val slot = lead + date - 1
            val x = pad + cellWidth * (slot % 7 + 0.5f)
            val y = top + cellHeight * (slot / 7 + 1.3f)
            val due = date in billDays && date >= now
            val paid = date in billDays && date < now
            if (due || paid) {
                fill.color = if (due) palette.accent else faint
                canvas.drawCircle(x, y, radius, fill)
            }
            if (date == now) {
                fill.color = palette.text
                fill.style = Paint.Style.STROKE
                fill.strokeWidth = 1.4f
                canvas.drawCircle(x, y, radius + if (due) 1.6f else 0f, fill)
                fill.style = Paint.Style.FILL
            }
            label(
                date.toString(), x, y + size * 0.35f, size,
                when {
                    due -> onAccent
                    date < now -> palette.subtext
                    else -> palette.text
                },
                if (due || paid || date == now) bold else regular,
                Paint.Align.CENTER,
            )
        }

        if (footer > 0 && next != null) {
            fill.color = faint
            canvas.drawRect(pad, bottom + 7f, w - pad, bottom + 8f, fill)
            val y = bottom + footer - 9f
            badge(next, pad + 9f, y, 9f)
            val amount = min(measure(next.amount, 13f, medium), w * 0.35f)
            label(next.amount, w - pad, y + 4.5f, 13f, palette.text, medium, Paint.Align.RIGHT, amount, shrink = true)
            val room = w - pad * 2 - 34f - amount
            val due = ", " + whenText(next).let {
                if (next.daysAway <= 1) it.lowercase(Locale.ENGLISH) else it
            }
            // A long name is cut before the day it is due.
            val name = cut(
                next.name, 13f, regular,
                max(room - measure(due, 13f, regular), room * 0.4f),
            )
            label("$name$due", pad + 26f, y + 4.5f, 13f, palette.text, maxWidth = room)
        }
    }

    private fun message(w: Float, h: Float, message: String) {
        val low = h < 90f
        val glass = if (low) 0f else min(h * 0.4f, 60f)
        val size = if (low) 11f else 13f
        val lineHeight = if (low) 13.5f else 17f
        val words = message.split(" ")
        val lines = mutableListOf("")
        for (word in words) {
            val joined = "${lines.last()} $word".trim()
            if (measure(joined, size, regular) <= w - 28f) lines[lines.lastIndex] = joined
            else lines += word
        }
        val above = if (low) 0f else glass + 10f
        var y = (h - above - lines.size * lineHeight) / 2
        if (!low) drawGlass((w - glass * 0.8f) / 2, y, glass, 0.6f)
        y += above + lineHeight * 0.75f
        for (line in lines) {
            label(line, w / 2, y, size, palette.subtext, align = Paint.Align.CENTER)
            y += lineHeight
        }
    }

    // ---- Pieces ----

    /** An 80x100 hourglass: sand above is still to pay, sand below is paid. */
    private fun drawGlass(x: Float, y: Float, height: Float, level: Float) {
        canvas.save()
        canvas.translate(x, y)
        canvas.scale(height / 100f, height / 100f)
        val glass = Path().apply {
            moveTo(12f, 8f); lineTo(68f, 8f)
            cubicTo(68f, 30f, 45f, 38f, 45f, 50f)
            cubicTo(45f, 62f, 68f, 70f, 68f, 92f)
            lineTo(12f, 92f)
            cubicTo(12f, 70f, 35f, 62f, 35f, 50f)
            cubicTo(35f, 38f, 12f, 30f, 12f, 8f)
            close()
        }
        fill.color = faint
        canvas.drawPath(glass, fill)
        canvas.save()
        canvas.clipPath(glass)
        fill.color = palette.accent
        if (level > 0f) {
            canvas.drawRect(0f, 12f + (1 - level) * 30f, 80f, 50f, fill)
        }
        if (level > 0f && level < 1f) {
            canvas.drawRect(38.6f, 48f, 41.4f, 92f, fill)
        }
        if (level < 1f) {
            val sand = 90f - (1 - level) * 46f
            val hill = min(9f, (92f - sand) * 0.6f)
            canvas.drawPath(
                Path().apply {
                    moveTo(0f, 95f); lineTo(0f, sand + hill)
                    quadTo(40f, sand - hill, 80f, sand + hill)
                    lineTo(80f, 95f); close()
                },
                fill,
            )
        }
        canvas.restore()
        fill.color = palette.text
        canvas.drawRoundRect(6f, 2f, 74f, 10f, 4f, 4f, fill)
        canvas.drawRoundRect(6f, 90f, 74f, 98f, 4f, 4f, fill)
        canvas.restore()
    }

    /** The service's logo, or its category emoji where there is none. */
    private fun badge(bill: WidgetSchedule.Bill, x: Float, y: Float, radius: Float) {
        val logo = logo(bill.logo)
        fill.color = if (logo != null) Color.WHITE else faint
        canvas.drawCircle(x, y, radius, fill)
        if (logo != null) {
            val inner = radius * 0.92f
            canvas.save()
            canvas.clipPath(Path().apply { addCircle(x, y, inner, Path.Direction.CW) })
            val fit = inner * 2 / max(logo.width, logo.height)
            val halfW = logo.width * fit / 2
            val halfH = logo.height * fit / 2
            canvas.drawBitmap(
                logo, null, RectF(x - halfW, y - halfH, x + halfW, y + halfH),
                Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG),
            )
            canvas.restore()
        } else {
            label(bill.icon, x, y + radius * 0.4f, radius * 1.05f, palette.text, align = Paint.Align.CENTER)
        }
    }

    private fun logo(asset: String): Bitmap? {
        if (!asset.startsWith("assets/")) return null
        return logos.getOrPut(asset) {
            try {
                context.assets.open("flutter_assets/$asset").use { stream ->
                    val bytes = stream.readBytes()
                    val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
                    options.inSampleSize =
                        max(1, max(options.outWidth, options.outHeight) / 160)
                    options.inJustDecodeBounds = false
                    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
                }
            } catch (_: Exception) {
                null
            }
        }
    }

    private val logos = mutableMapOf<String, Bitmap?>()

    private fun whenText(bill: WidgetSchedule.Bill): String {
        val weekday = SimpleDateFormat("EEE", Locale.ENGLISH).format(bill.date.time)
        return when (bill.daysAway) {
            0 -> "Today"
            1 -> "Tomorrow"
            in 2..13 -> "$weekday, in ${bill.daysAway} days"
            else -> {
                val sameYear = bill.date.get(Calendar.YEAR) == today.get(Calendar.YEAR)
                val pattern = if (sameYear || bill.daysAway < 300) "EEE, MMM d" else "MMM d, yyyy"
                SimpleDateFormat(pattern, Locale.ENGLISH).format(bill.date.time)
            }
        }
    }

    private fun measure(value: String, size: Float, face: Typeface): Float {
        text.typeface = face
        text.textSize = size
        return text.measureText(value)
    }

    /** [value], ending in "…" when it is wider than [maxWidth]. */
    private fun cut(value: String, size: Float, face: Typeface, maxWidth: Float): String =
        if (measure(value, size, face) <= maxWidth) value
        else TextUtils.ellipsize(value, text, maxWidth, TextUtils.TruncateAt.END).toString()

    /**
     * One line of text. When it is too long it is cut with "…", or with
     * [shrink] made smaller until it fits, so an amount is never cut.
     */
    private fun label(
        value: String,
        x: Float,
        y: Float,
        size: Float,
        color: Int,
        face: Typeface = regular,
        align: Paint.Align = Paint.Align.LEFT,
        maxWidth: Float = Float.MAX_VALUE,
        shrink: Boolean = false,
    ) {
        val shown = if (shrink) value else cut(value, size, face, maxWidth)
        val width = measure(shown, size, face)
        if (shrink && width > maxWidth) text.textSize = size * maxWidth / width
        text.color = color
        text.textAlign = align
        canvas.drawText(shown, x, y, text)
    }

    private companion object {
        const val NO_BILLS = "Add a subscription to see it here"

        val regular: Typeface = Typeface.create("sans-serif", Typeface.NORMAL)
        val medium: Typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        val bold: Typeface = Typeface.create("sans-serif", Typeface.BOLD)

        /** Below this height there is room for a single row only. */
        const val LOW = 70f

        /** How wide the glass is, compared to its height. */
        const val GLASS_WIDTH = 0.68f

        fun blend(top: Int, bottom: Int, amount: Float): Int {
            fun mix(a: Int, b: Int) = (a * amount + b * (1 - amount)).roundToInt()
            return Color.rgb(
                mix(Color.red(top), Color.red(bottom)),
                mix(Color.green(top), Color.green(bottom)),
                mix(Color.blue(top), Color.blue(bottom)),
            )
        }

        fun luminance(color: Int): Float =
            (0.2126f * Color.red(color) + 0.7152f * Color.green(color) +
                0.0722f * Color.blue(color)) / 255f
    }
}
