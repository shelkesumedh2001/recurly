package com.sumedh.recurly

import android.content.SharedPreferences
import org.json.JSONArray
import org.json.JSONObject
import java.text.ParseException
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Locale
import java.util.concurrent.TimeUnit

/** The data written by lib/utils/widget_schedule.dart. */
class WidgetSchedule private constructor(private val json: JSONObject) {

    class Palette(val background: Int, val text: Int, val subtext: Int, val accent: Int)

    class Bill(
        val name: String,
        val amount: String,
        val logo: String,
        val icon: String,
        val date: Calendar,
        val daysAway: Int,
    )

    /** One day's numbers; [level] is the share of the month still to pay. */
    class Day(
        val left: String,
        val paid: String,
        val total: String,
        val level: Float,
        val hasBills: Boolean,
    )

    val light = palette("light")
    val dark = palette("dark")

    private val bills: List<JSONObject> = json.getJSONArray("bills").objects()

    /** Null once the schedule has run out, after two months without the app. */
    fun day(today: Calendar): Day? {
        val key = format().format(today.time)
        return json.getJSONArray("days").objects()
            .firstOrNull { it.getString("date") == key }
            ?.let {
                Day(
                    left = it.getString("left"),
                    paid = it.getString("paid"),
                    total = it.getString("total"),
                    level = it.getDouble("level").toFloat(),
                    hasBills = it.getBoolean("hasBills"),
                )
            }
    }

    /** Bills from [today] on, soonest first. */
    fun upcoming(today: Calendar): List<Bill> =
        bills.mapNotNull { bill(it, today) }.filter { it.daysAway >= 0 }

    /** Days of [today]'s month with a bill. */
    fun billDays(today: Calendar): Set<Int> =
        bills.mapNotNull { bill(it, today)?.date }
            .filter {
                it.get(Calendar.YEAR) == today.get(Calendar.YEAR) &&
                    it.get(Calendar.MONTH) == today.get(Calendar.MONTH)
            }
            .map { it.get(Calendar.DAY_OF_MONTH) }
            .toSet()

    private fun bill(json: JSONObject, today: Calendar): Bill? {
        val date = Calendar.getInstance()
        date.time = try {
            format().parse(json.getString("date")) ?: return null
        } catch (_: ParseException) {
            return null
        }
        return Bill(
            name = json.getString("name"),
            amount = json.getString("amount"),
            logo = json.getString("logo"),
            icon = json.getString("icon"),
            date = date,
            daysAway = dayNumber(date) - dayNumber(today),
        )
    }

    private fun palette(key: String): Palette {
        val colors = json.getJSONObject(key)
        return Palette(
            background = colors.getLong("background").toInt(),
            text = colors.getLong("text").toInt(),
            subtext = colors.getLong("subtext").toInt(),
            accent = colors.getLong("accent").toInt(),
        )
    }

    companion object {
        private const val KEY = "schedule"

        /** Null before the app has been opened for the first time. */
        fun read(data: SharedPreferences): WidgetSchedule? =
            data.getString(KEY, null)?.let {
                try {
                    WidgetSchedule(JSONObject(it))
                } catch (_: Exception) {
                    null
                }
            }

        private fun format() = SimpleDateFormat("yyyy-MM-dd", Locale.US)

        /** Calendar day as a running number, unaffected by clock changes. */
        private fun dayNumber(day: Calendar): Int =
            TimeUnit.MILLISECONDS.toDays(
                day.timeInMillis + day.timeZone.getOffset(day.timeInMillis),
            ).toInt()

        private fun JSONArray.objects() = List(length()) { getJSONObject(it) }
    }
}
