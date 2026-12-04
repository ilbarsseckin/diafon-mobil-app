package com.ilbarslab.smartdiafon

import android.app.Activity
import android.app.StatusBarManager
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.graphics.drawable.Icon
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * "mobildiafon/kisayol": uygulamadan "Kapı Aç" widget'ını ana ekrana / düğmeyi hızlı ayarlara ekletir.
 *   widgetEkle -> {ok}   (Android 8+, başlatıcı destekliyorsa sistem "ekle?" sorar; sonra kapı seçilir)
 *   dugmeEkle  -> {ok, sonuc}   (Android 13+, sistem "hızlı ayarlara eklensin mi?" sorar)
 *   destek     -> {widget, dugme}
 */
class KisayolKanali(private val act: Activity, messenger: BinaryMessenger) {
    init {
        MethodChannel(messenger, "mobildiafon/kisayol").setMethodCallHandler { call, result ->
            when (call.method) {
                "destek" -> result.success(mapOf("widget" to widgetDestek(), "dugme" to (Build.VERSION.SDK_INT >= 33)))
                "widgetEkle" -> {
                    if (!widgetDestek()) { result.success(mapOf("ok" to false)); return@setMethodCallHandler }
                    val mgr = AppWidgetManager.getInstance(act)
                    val ok = mgr.requestPinAppWidget(ComponentName(act, DoorWidgetProvider::class.java), null, null)
                    result.success(mapOf("ok" to ok))
                }
                "dugmeEkle" -> {
                    if (Build.VERSION.SDK_INT < 33) { result.success(mapOf("ok" to false, "sonuc" to -1)); return@setMethodCallHandler }
                    val sbm = act.getSystemService(StatusBarManager::class.java)
                    sbm.requestAddTileService(
                        ComponentName(act, DoorTileService::class.java),
                        "Kapı Aç",
                        Icon.createWithResource(act, R.drawable.ic_kapi),
                        act.mainExecutor
                    ) { kod -> result.success(mapOf("ok" to (kod == StatusBarManager.TILE_ADD_REQUEST_RESULT_TILE_ADDED || kod == StatusBarManager.TILE_ADD_REQUEST_RESULT_TILE_ALREADY_ADDED), "sonuc" to kod)) }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun widgetDestek(): Boolean =
        Build.VERSION.SDK_INT >= 26 && AppWidgetManager.getInstance(act).isRequestPinAppWidgetSupported
}
