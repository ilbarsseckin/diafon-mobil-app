package com.ilbarslab.smartdiafon

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.widget.Toast
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/** Widget ve hızlı ayarlar düğmesi için ortak kapı işlemleri (uygulamanın giriş token'ı ile). */
data class Kapi(val id: String, val name: String, val buildingName: String) {
    /** Birden çok binada kapısı olan kullanıcı için "Bina · Kapı" */
    fun etiket(cokBina: Boolean) = if (cokBina) "$buildingName · $name" else name
}

object KapiApi {
    private const val BASE = "https://mobildiafon.com/api"
    private const val PREF = "md_kapi_kisayol"

    fun token(ctx: Context): String? =
        ctx.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            .getString("flutter.nfc_auth_token", null)?.takeIf { it.isNotEmpty() }

    private fun prefs(ctx: Context) = ctx.getSharedPreferences(PREF, Context.MODE_PRIVATE)

    /** Sunucudan kapıları çeker (ağ yoksa son bilinen liste). Son kullanılan kapı en üstte. Ana thread'de çağırmayın. */
    fun kapilar(ctx: Context): List<Kapi> {
        val tok = token(ctx) ?: return emptyList()
        var liste: List<Kapi>? = null
        try {
            val c = URL("$BASE/door/my-doors").openConnection() as HttpURLConnection
            c.connectTimeout = 8000
            c.readTimeout = 10000
            c.setRequestProperty("Authorization", "Bearer $tok")
            if (c.responseCode in 200..299) {
                val j = JSONObject(c.inputStream.bufferedReader().use { it.readText() })
                val arr = j.optJSONArray("doors") ?: JSONArray()
                prefs(ctx).edit().putString("liste", arr.toString()).apply()
                liste = coz(arr)
            }
        } catch (_: Exception) {}
        return kapilarSirali(ctx, liste ?: kayitli(ctx))
    }

    fun kayitli(ctx: Context): List<Kapi> =
        try { coz(JSONArray(prefs(ctx).getString("liste", "[]"))) } catch (_: Exception) { emptyList() }

    private fun coz(arr: JSONArray): List<Kapi> = (0 until arr.length()).mapNotNull { i ->
        val o = arr.optJSONObject(i) ?: return@mapNotNull null
        val id = o.optString("id")
        if (id.isEmpty()) null else Kapi(id, o.optString("name", "Kapı"), o.optString("buildingName", "Bina"))
    }

    fun kapilarSirali(ctx: Context, l: List<Kapi>): List<Kapi> {
        val p = prefs(ctx)
        return l.sortedByDescending { p.getLong("son_" + it.id, 0L) }
    }

    fun cokBina(l: List<Kapi>) = l.map { it.buildingName }.toSet().size > 1

    /** Kapıyı açar: (başarılı mı, mesaj). Ana thread'de çağırmayın. */
    fun ac(ctx: Context, kapiId: String, ad: String): Pair<Boolean, String> {
        val tok = token(ctx) ?: return false to "Önce MobilDiafon'a giriş yapın"
        return try {
            val c = URL("$BASE/door/open").openConnection() as HttpURLConnection
            c.requestMethod = "POST"
            c.connectTimeout = 8000
            c.readTimeout = 12000
            c.doOutput = true
            c.setRequestProperty("Content-Type", "application/json")
            c.setRequestProperty("Authorization", "Bearer $tok")
            c.outputStream.use { it.write(JSONObject().put("doorId", kapiId).toString().toByteArray()) }
            if (c.responseCode == 401) return false to "Oturum süresi doldu, uygulamaya tekrar giriş yapın"
            val body = (if (c.responseCode in 200..299) c.inputStream else c.errorStream)
                ?.bufferedReader()?.use { it.readText() } ?: "{}"
            val j = JSONObject(body)
            val ok = j.optBoolean("success", false)
            if (ok) prefs(ctx).edit().putLong("son_$kapiId", System.currentTimeMillis()).apply()
            ok to (if (ok) "$ad açıldı" else j.optString("message", "Kapı açılamadı"))
        } catch (e: Exception) {
            false to "Bağlantı hatası"
        }
    }

    fun bildir(ctx: Context, ok: Boolean, mesaj: String) {
        Handler(Looper.getMainLooper()).post {
            Toast.makeText(ctx.applicationContext, (if (ok) "🔓 " else "✕ ") + mesaj, Toast.LENGTH_SHORT).show()
        }
        if (!ok) return
        try {
            val v = ctx.getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
            if (Build.VERSION.SDK_INT >= 26) v.vibrate(VibrationEffect.createOneShot(150, VibrationEffect.DEFAULT_AMPLITUDE))
            else @Suppress("DEPRECATION") v.vibrate(150)
        } catch (_: Exception) {}
    }

    // ---- Widget -> kapı eşlemesi ----
    fun widgetKaydet(ctx: Context, widgetId: Int, k: Kapi) {
        prefs(ctx).edit()
            .putString("w_${widgetId}_id", k.id)
            .putString("w_${widgetId}_ad", k.name)
            .putString("w_${widgetId}_bina", k.buildingName)
            .apply()
    }

    /** Widget'ın kapısı: (kapı id, kapı adı, bina adı) */
    fun widgetKapi(ctx: Context, widgetId: Int): Triple<String, String, String>? {
        val p = prefs(ctx)
        val id = p.getString("w_${widgetId}_id", null) ?: return null
        val ad = p.getString("w_${widgetId}_ad", null) ?: "Kapı"
        val bina = p.getString("w_${widgetId}_bina", null)
        // Eski kayıt "Bina · Kapı" biçimindeyse ayır
        if (bina == null && ad.contains(" · ")) return Triple(id, ad.substringAfterLast(" · "), ad.substringBeforeLast(" · "))
        return Triple(id, ad, bina ?: "")
    }

    fun widgetSil(ctx: Context, widgetId: Int) {
        prefs(ctx).edit().remove("w_${widgetId}_id").remove("w_${widgetId}_ad").remove("w_${widgetId}_bina").apply()
    }
}
