package com.ilbarslab.smartdiafon

import android.app.Activity
import android.app.AlertDialog
import android.appwidget.AppWidgetManager
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.widget.Toast

/** Widget eklenirken: "Bu widget hangi kapıyı açsın?" */
class DoorWidgetConfigActivity : Activity() {
    private var wid = AppWidgetManager.INVALID_APPWIDGET_ID

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        wid = intent?.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
            ?: AppWidgetManager.INVALID_APPWIDGET_ID
        setResult(RESULT_CANCELED, Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, wid))
        if (wid == AppWidgetManager.INVALID_APPWIDGET_ID) { finish(); return }

        if (KapiApi.token(this) == null) {
            Toast.makeText(this, "Önce MobilDiafon uygulamasına giriş yapın", Toast.LENGTH_LONG).show()
            finish(); return
        }
        Thread {
            val l = KapiApi.kapilar(this)
            Handler(Looper.getMainLooper()).post { if (!isFinishing) goster(l) }
        }.start()
    }

    private fun goster(l: List<Kapi>) {
        if (l.isEmpty()) {
            AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Light_Dialog_Alert)
                .setTitle("Açılabilir kapı yok")
                .setMessage("Rölesi bağlı bir kapınız yok. Yöneticiniz kapıya Shelly röle bağladığında burada görünür.")
                .setPositiveButton("Tamam") { _, _ -> finish() }
                .setOnCancelListener { finish() }
                .show()
            return
        }
        val cok = KapiApi.cokBina(l)
        val etiketler = l.map { it.etiket(cok) }.toTypedArray()
        AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Light_Dialog_Alert)
            .setTitle("Bu düğme hangi kapıyı açsın?")
            .setItems(etiketler) { _, i ->
                KapiApi.widgetKaydet(this, wid, l[i])
                DoorWidgetProvider.ciz(this, AppWidgetManager.getInstance(this), wid, null)
                setResult(RESULT_OK, Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, wid))
                finish()
            }
            .setOnCancelListener { finish() }
            .show()
    }
}
