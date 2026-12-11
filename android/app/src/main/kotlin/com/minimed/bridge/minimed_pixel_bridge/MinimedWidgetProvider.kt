package com.minimed.bridge.minimed_pixel_bridge

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.graphics.Color
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetPlugin
import es.antonborri.home_widget.HomeWidgetProvider
import kotlin.math.abs

class MinimedWidgetProvider : HomeWidgetProvider() {

    internal data class WidgetPresentation(
        val predLine: String,
        val updatedColorHex: String,
        val sgColorHex: String,
        val predColorHex: String
    )

    companion object {
        fun updateAllWidgets(context: Context) {
            val intent = Intent(context, MinimedWidgetProvider::class.java).apply {
                action = AppWidgetManager.ACTION_APPWIDGET_UPDATE
                val ids = AppWidgetManager.getInstance(context).getAppWidgetIds(
                    android.content.ComponentName(context, MinimedWidgetProvider::class.java)
                )
                putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids)
            }
            context.sendBroadcast(intent)
        }

        internal fun evaluateWidgetPresentation(
            sgInt: Int?,
            trendCode: String,
            ageLabel: String,
            isStale: Boolean,
            sensorAlertTitle: String?,
            predValidated: Boolean,
            predSg: Int?,
            rawTargetLow: Int?,
            rawTargetHigh: Int?
        ): WidgetPresentation {
            val targetLow = (rawTargetLow ?: 70).coerceIn(50, 120)
            val rawHigh = (rawTargetHigh ?: 180).coerceIn(120, 300)
            val targetHigh = maxOf(targetLow + 20, rawHigh)
            val severeHigh = maxOf(250, targetHigh + 50)

            val predLine = when {
                !sensorAlertTitle.isNullOrBlank() -> "⚠️ $sensorAlertTitle"
                sgInt == null || sgInt <= 0 -> "Previsão indisponível"
                isStale -> "⚠️ Leitura desatualizada ($ageLabel)"
                sgInt < 54 -> "⚠️ Alerta crítico: hipoglicemia grave"
                sgInt < targetLow -> "⚠️ Atenção: glicose baixa (<$targetLow)"
                trendCode == "DOWN_DOUBLE" || trendCode == "DOUBLE_DOWN" -> "⚠️ Glicose a descer rapidamente"
                sgInt > severeHigh -> "⚠️ Atenção: glicose muito elevada"
                sgInt > targetHigh -> "⚠️ Atenção: glicose acima do alvo (>$targetHigh)"
                trendCode == "UP_DOUBLE" || trendCode == "DOUBLE_UP" -> "⚠️ Glicose a subir rapidamente"
                predValidated && predSg != null -> "Em 30 min: $predSg mg/dL (estimativa)"
                else -> "Previsão indisponível"
            }

            if (!sensorAlertTitle.isNullOrBlank() || isStale) {
                return WidgetPresentation(
                    predLine = predLine,
                    updatedColorHex = "#FFFF8A80",
                    sgColorHex = "#FFCBB19D",
                    predColorHex = "#FFFF8A80"
                )
            }

            if (sgInt != null && sgInt > 0) {
                return when {
                    sgInt < targetLow -> WidgetPresentation(
                        predLine = predLine,
                        updatedColorHex = "#FFCBB19D",
                        sgColorHex = "#FFFF8A80",
                        predColorHex = "#FFFF8A80"
                    )
                    sgInt > targetHigh -> WidgetPresentation(
                        predLine = predLine,
                        updatedColorHex = "#FFCBB19D",
                        sgColorHex = "#FFFFCA80",
                        predColorHex = "#FFFFCA80"
                    )
                    else -> WidgetPresentation(
                        predLine = predLine,
                        updatedColorHex = "#FFCBB19D",
                        sgColorHex = "#FFF6EFEA",
                        predColorHex = "#FFFFCCA7"
                    )
                }
            }

            return WidgetPresentation(
                predLine = predLine,
                updatedColorHex = "#FFCBB19D",
                sgColorHex = "#FFCBB19D",
                predColorHex = "#FFCBB19D"
            )
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == AppWidgetManager.ACTION_APPWIDGET_UPDATE) {
            MinimedRichNotificationService.showOrUpdate(context)
        }
        super.onReceive(context, intent)
    }

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences
    ) {
        MinimedRichNotificationService.showOrUpdate(context)

        for (widgetId in appWidgetIds) {
            val views = RemoteViews(context.packageName, R.layout.minimed_widget)

            val sgValueStr = widgetData.getString("sg_value", null)
            val trendCode = widgetData.getString("sg_trend", "NONE") ?: "NONE"
            val trendArrow = widgetData.getString("sg_trend_arrow", "→") ?: "→"
            val tirPercent = widgetData.getString("tir_percent", "--%") ?: "--%"
            val rawIob = widgetData.getString("active_insulin", null)
            val fallbackUpdated = widgetData.getString("last_updated", "--") ?: "--"
            val timestampStr = widgetData.getString("last_timestamp_ms", null)

            val (ageLabel, isStale) = computeAgeStatus(timestampStr, fallbackUpdated)
            val sgInt = sgValueStr?.toIntOrNull()
            val sgDisplay = if (sgInt != null && sgInt > 0) "$sgInt mg/dL" else "-- mg/dL"

            val trendDesc = widgetData.getString("sg_trend_text_pt", null) ?: trendDescriptionPt(trendCode)
            val predSg = widgetData.getString("predicted_30m_sg", null)?.toIntOrNull()?.takeIf { it in 20..600 }
            val predValidated = widgetData.getString("predicted_30m_validated", "false") == "true"
            val sensorAlertTitle = widgetData.getString("sensor_alert_title", null)?.trim()
                ?.takeIf { it.isNotEmpty() }
                ?: widgetData.getString("sensor_warning_text", null)?.trim()?.takeIf { it.isNotEmpty() }
            val sensorInvalidatesSg = widgetData.getString("sensor_alert_invalidates_sg", "false") == "true"
            val rawTargetLow = widgetData.getString("target_low_mgdl", null)?.toIntOrNull()
            val rawTargetHigh = widgetData.getString("target_high_mgdl", null)?.toIntOrNull()

            val presentation = evaluateWidgetPresentation(
                sgInt = sgInt,
                trendCode = trendCode,
                ageLabel = ageLabel,
                isStale = isStale,
                sensorAlertTitle = sensorAlertTitle,
                predValidated = predValidated,
                predSg = predSg,
                rawTargetLow = rawTargetLow,
                rawTargetHigh = rawTargetHigh
            )
            val iobDisplay = formatPortugueseDecimal(rawIob) ?: "-- U"

            views.setTextViewText(R.id.widget_title, "MiniMed 780G")
            views.setTextViewText(R.id.widget_updated, ageLabel)
            views.setTextViewText(
                R.id.widget_sg_value,
                if (sensorInvalidatesSg && sensorAlertTitle != null) "-- mg/dL" else sgDisplay
            )
            views.setTextViewText(
                R.id.widget_sg_trend,
                if (!sensorInvalidatesSg && sgInt != null && sgInt > 0) trendArrow else ""
            )
            views.setTextViewText(
                R.id.widget_trend_label,
                if (sensorAlertTitle != null && sensorInvalidatesSg) sensorAlertTitle
                else if (sgInt == null || sgInt <= 0) "Sem leitura disponível"
                else if (isStale) "$trendDesc · antiga"
                else trendDesc
            )
            views.setTextViewText(R.id.widget_prediction_line, presentation.predLine)
            views.setTextViewText(R.id.widget_tir_pill, "No alvo: $tirPercent · 24h")
            views.setTextViewText(R.id.widget_iob_pill, iobDisplay)

            views.setTextColor(R.id.widget_updated, Color.parseColor(presentation.updatedColorHex))
            views.setTextColor(R.id.widget_sg_value, Color.parseColor(presentation.sgColorHex))
            views.setTextColor(R.id.widget_prediction_line, Color.parseColor(presentation.predColorHex))

            val launchIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val pendingIntent = PendingIntent.getActivity(
                context,
                widgetId,
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            views.setOnClickPendingIntent(R.id.widget_root, pendingIntent)

            appWidgetManager.updateAppWidget(widgetId, views)
        }
    }

    private fun trendDescriptionPt(code: String): String {
        return when (code.uppercase()) {
            "UP" -> "Glicose a subir"
            "UP_DOUBLE", "DOUBLE_UP" -> "Glicose a subir rapidamente"
            "DOWN" -> "Glicose a descer"
            "DOWN_DOUBLE", "DOUBLE_DOWN" -> "Glicose a descer rapidamente"
            else -> "Glicose estável"
        }
    }

    private fun formatPortugueseDecimal(raw: String?): String? {
        if (raw.isNullOrBlank()) return null
        return raw.replace('.', ',')
    }

    private fun computeAgeStatus(timestampStr: String?, fallback: String): Pair<String, Boolean> {
        val epochMs = timestampStr?.toLongOrNull() ?: return Pair(fallback, false)
        if (epochMs <= 0L) return Pair(fallback, false)
        val diffMs = abs(System.currentTimeMillis() - epochMs)
        val mins = (diffMs / 60000L).toInt()
        val stale = mins > 15
        val label = when {
            mins < 1 -> "agora"
            mins < 60 -> "há ${mins} min"
            else -> {
                val hrs = mins / 60
                val remMins = mins % 60
                if (remMins == 0) "há ${hrs}h" else "há ${hrs}h ${remMins}m"
            }
        }
        return Pair(label, stale)
    }
}
