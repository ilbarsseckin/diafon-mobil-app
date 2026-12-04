package com.ilbarslab.smartdiafon

import android.app.Activity
import android.app.AlertDialog
import android.os.Bundle
import android.os.Handler
import android.os.Looper

/** Hızlı ayarlar düğmesinden: "Hangi kapı?" penceresi. Seçilen kapı açılır, pencere kapanır. */
class DoorPickActivity : Activity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val kayitli = KapiApi.kayitli(this)
        if (kayitli.isNotEmpty()) goster(KapiApi.kapilarSirali(this, kayitli))
        else Thread {
            val l = KapiApi.kapilar(this)
            Handler(Looper.getMainLooper()).post { if (!isFinishing) goster(l) }
        }.start()
        // Arka planda listeyi tazele (bir sonraki açılış için)
        if (kayitli.isNotEmpty()) Thread { KapiApi.kapilar(this) }.start()
    }

    private fun goster(l: List<Kapi>) {
        if (l.isEmpty()) {
            KapiApi.bildir(this, false, "Rölesi bağlı kapınız yok")
            finish(); return
        }
        val cok = KapiApi.cokBina(l)
        AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Light_Dialog_Alert)
            .setTitle("Hangi kapıyı açalım?")
            .setItems(l.map { "🚪  " + it.etiket(cok) }.toTypedArray()) { _, i ->
                val k = l[i]
                val app = applicationContext
                Thread {
                    val (ok, mesaj) = KapiApi.ac(app, k.id, k.name)
                    KapiApi.bildir(app, ok, mesaj)
                }.start()
                finish()
            }
            .setNegativeButton("Vazgeç") { _, _ -> finish() }
            .setOnCancelListener { finish() }
            .show()
    }
}
