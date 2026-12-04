package com.ilbarslab.smartdiafon

import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/**
 * Hızlı ayarlar "Kapı Aç" düğmesi.
 * Tek kapı -> doğrudan açar. Birden çok kapı -> küçük seçim penceresi (son açılan en üstte).
 * Kilitliyken önce telefon kilidini açtırır (unlockAndRun).
 */
class DoorTileService : TileService() {

    override fun onStartListening() {
        super.onStartListening()
        qsTile?.let {
            it.state = if (KapiApi.token(this) != null) Tile.STATE_INACTIVE else Tile.STATE_UNAVAILABLE
            it.label = "Kapı Aç"
            it.updateTile()
        }
    }

    override fun onClick() {
        super.onClick()
        if (isLocked) unlockAndRun { calis() } else calis()
    }

    private fun calis() {
        if (KapiApi.token(this) == null) {
            KapiApi.bildir(this, false, "Önce MobilDiafon'a giriş yapın")
            return
        }
        val kayitli = KapiApi.kayitli(this)
        // Tek kapı biliniyorsa beklemeden aç; değilse seçim penceresi listeyi kendisi yeniler
        if (kayitli.size == 1) {
            ac(kayitli[0])
            return
        }
        if (kayitli.isEmpty()) {
            Thread {
                val l = KapiApi.kapilar(this)
                when {
                    l.isEmpty() -> KapiApi.bildir(this, false, "Rölesi bağlı kapınız yok")
                    l.size == 1 -> ac(l[0])
                    else -> secimAc()
                }
            }.start()
            return
        }
        secimAc()
    }

    private fun ac(k: Kapi) {
        qsTile?.let { it.state = Tile.STATE_ACTIVE; it.updateTile() }
        Thread {
            val (ok, mesaj) = KapiApi.ac(this, k.id, k.name)
            KapiApi.bildir(this, ok, mesaj)
            try { Thread.sleep(1500) } catch (_: Exception) {}
            qsTile?.let { it.state = Tile.STATE_INACTIVE; it.updateTile() }
        }.start()
    }

    private fun secimAc() {
        val i = Intent(this, DoorPickActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (Build.VERSION.SDK_INT >= 34) {
            startActivityAndCollapse(
                PendingIntent.getActivity(this, 0, i, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            )
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(i)
        }
    }
}
