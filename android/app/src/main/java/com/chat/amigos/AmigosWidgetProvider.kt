package com.chat.amigos

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetProvider

/** Home-screen widget: unread message counts (no names or text). */
class AmigosWidgetProvider : HomeWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        val unread = widgetData.getInt("unread", 0)
        val chats = widgetData.getInt("unread_chats", 0)
        val open = PendingIntent.getActivity(
            context,
            0,
            Intent(context, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        for (id in appWidgetIds) {
            val views = RemoteViews(context.packageName, R.layout.amigos_widget)
            views.setTextViewText(
                R.id.widget_count,
                if (unread > 99) "99+" else unread.toString(),
            )
            views.setTextViewText(
                R.id.widget_line,
                when {
                    unread == 0 -> "No new messages"
                    chats <= 1 -> if (unread == 1) "1 new message" else "$unread new messages"
                    else -> "$unread new messages in $chats chats"
                },
            )
            views.setOnClickPendingIntent(R.id.widget_root, open)
            appWidgetManager.updateAppWidget(id, views)
        }
    }
}
