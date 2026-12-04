package com.ilbarslab.smartdiafon

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews

/** Ana ekran "Kapı Aç" widget'ı: her widget bir kapıya bağlı, dokununca o kapı açılır. */
class DoorWidgetProvider : AppWidgetProvider() {

    override fun onUpdate(ctx: Context, mgr: AppWidgetManager, ids: IntArray) {
        for (id in ids) ciz(ctx, mgr, id, null)
    }

    override fun onDeleted(ctx: Context, ids: IntArray) {
        for (id in ids) KapiApi.widgetSil(ctx, id)
    }

    override fun onReceive(ctx: Context, intent: Intent) {
        super.onReceive(ctx, intent)
        if (intent.action != ACTION_AC) return
        val wid = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, -1)
        val kapi = KapiApi.widgetKapi(ctx, wid) ?: return
        val mgr = AppWidgetManager.getInstance(ctx)
        val bekle = goAsync()
        ciz(ctx, mgr, wid, "Açılıyor…")
        Thread {
            try {
                val (ok, mesaj) = KapiApi.ac(ctx, kapi.first, kapi.second)
                KapiApi.bildir(ctx, ok, mesaj)
                ciz(ctx, mgr, wid, if (ok) "Açıldı ✓" else "Açılamadı")
                Thread.sleep(2500)
                ciz(ctx, mgr, wid, null)
            } finally {
                bekle.finish()
            }
        }.start()
    }

    companion object {
        const val ACTION_AC = "com.ilbarslab.smartdiafon.KAPI_AC"

        fun ciz(ctx: Context, mgr: AppWidgetManager, wid: Int, durum: String?) {
            val v = RemoteViews(ctx.packageName, R.layout.door_widget)
            val kapi = KapiApi.widgetKapi(ctx, wid)
            v.setTextViewText(R.id.kapi_ad, kapi?.second ?: "Kapı seç")
            // Alt satır: bina adı; açılırken durum
            v.setTextViewText(R.id.kapi_durum, durum ?: (kapi?.third ?: ""))
            val pi = if (kapi != null) {
                PendingIntent.getBroadcast(
                    ctx, wid,
                    Intent(ctx, DoorWidgetProvider::class.java)
                        .setAction(ACTION_AC)
                        .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, wid),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
            } else {
                // Kapı seçilmemişse dokununca seçim ekranı
                PendingIntent.getActivity(
                    ctx, wid,
                    Intent(ctx, DoorWidgetConfigActivity::class.java)
                        .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, wid)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
            }
            v.setOnClickPendingIntent(R.id.kapi_kok, pi)
            mgr.updateAppWidget(wid, v)
        }

        fun hepsiniCiz(ctx: Context) {
            val mgr = AppWidgetManager.getInstance(ctx)
            for (id in mgr.getAppWidgetIds(ComponentName(ctx, DoorWidgetProvider::class.java))) ciz(ctx, mgr, id, null)
        }
    }
}
