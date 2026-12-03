import Flutter
import CoreNFC

/// "mobildiafon/nfc" kanali — Android NfcWriter.kt ile ayni sozlesme:
///   isAvailable -> {supported, enabled}
///   writeUri {url} -> NDEF URI kaydi yazar (hata kodlari: NO_NFC, CANCELLED, WRITE_FAILED)
///   cancel -> bekleyen yazmayi CANCELLED ile bitirir
/// iOS kendi "Telefonu etikete yaklastirin" sistem penceresini gosterir.
class NfcWriter: NSObject, NFCNDEFReaderSessionDelegate {
  private var session: NFCNDEFReaderSession?
  private var pending: FlutterResult?
  private var payload: NFCNDEFMessage?

  func register(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "mobildiafon/nfc", binaryMessenger: messenger)
    ch.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return }
      switch call.method {
      case "isAvailable":
        let ok = NFCNDEFReaderSession.readingAvailable
        result(["supported": ok, "enabled": ok])
      case "writeUri":
        let args = call.arguments as? [String: Any]
        guard let s = args?["url"] as? String, let url = URL(string: s) else {
          result(FlutterError(code: "BAD_ARGS", message: "Adres eksik", details: nil)); return
        }
        self.start(url: url, result: result)
      case "cancel":
        self.finish(FlutterError(code: "CANCELLED", message: "Iptal edildi", details: nil))
        self.session?.invalidate()
        self.session = nil
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func start(url: URL, result: @escaping FlutterResult) {
    guard NFCNDEFReaderSession.readingAvailable else {
      result(FlutterError(code: "NO_NFC", message: "Bu iPhone NFC etiket yazmayı desteklemiyor", details: nil)); return
    }
    guard let rec = NFCNDEFPayload.wellKnownTypeURIPayload(url: url) else {
      result(FlutterError(code: "BAD_ARGS", message: "Adres yazılamadı", details: nil)); return
    }
    // Onceki yarim kalan yazma varsa iptal et
    finish(FlutterError(code: "CANCELLED", message: "Iptal edildi", details: nil))
    session?.invalidate()

    pending = result
    payload = NFCNDEFMessage(records: [rec])
    let s = NFCNDEFReaderSession(delegate: self, queue: nil, invalidateAfterFirstRead: false)
    s.alertMessage = "Telefonun üst kısmını etikete yaklaştırın."
    session = s
    s.begin()
  }

  /// Bekleyen Flutter cevabini bir kez gonderir (ana thread'de).
  private func finish(_ value: Any?) {
    guard let r = pending else { return }
    pending = nil
    payload = nil
    DispatchQueue.main.async { r(value) }
  }

  // MARK: - NFCNDEFReaderSessionDelegate

  func readerSession(_ session: NFCNDEFReaderSession, didDetectNDEFs messages: [NFCNDEFMessage]) {
    // detect(tags:) uygulandigi icin kullanilmaz
  }

  func readerSessionDidBecomeActive(_ session: NFCNDEFReaderSession) {}

  func readerSession(_ session: NFCNDEFReaderSession, didInvalidateWithError error: Error) {
    if let e = error as? NFCReaderError {
      switch e.code {
      case .readerSessionInvalidationErrorUserCanceled,
           .readerSessionInvalidationErrorSessionTimeout:
        finish(FlutterError(code: "CANCELLED", message: "Iptal edildi", details: nil))
      case .readerSessionInvalidationErrorFirstNDEFTagRead:
        break
      default:
        finish(FlutterError(code: "WRITE_FAILED", message: "NFC oturumu kapandı: \(e.localizedDescription)", details: nil))
      }
    } else {
      finish(FlutterError(code: "WRITE_FAILED", message: error.localizedDescription, details: nil))
    }
    if self.session === session { self.session = nil }
  }

  func readerSession(_ session: NFCNDEFReaderSession, didDetect tags: [NFCNDEFTag]) {
    if tags.count > 1 {
      session.alertMessage = "Birden fazla etiket algılandı. Sadece birine yaklaştırın."
      DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(600)) { session.restartPolling() }
      return
    }
    guard let tag = tags.first, let msg = payload else { return }
    session.connect(to: tag) { [weak self] err in
      guard let self = self else { return }
      if err != nil { self.hata(session, "Etikete bağlanılamadı, tekrar deneyin."); return }
      tag.queryNDEFStatus { status, capacity, err in
        if err != nil { self.hata(session, "Etiket okunamadı, tekrar deneyin."); return }
        switch status {
        case .notSupported:
          self.hata(session, "Bu etiket NDEF desteklemiyor")
        case .readOnly:
          self.hata(session, "Etiket yazmaya kapalı (kilitli)")
        case .readWrite:
          if msg.length > capacity {
            self.hata(session, "Etiket kapasitesi yetersiz"); return
          }
          tag.writeNDEF(msg) { err in
            if let err = err {
              self.hata(session, "Etiket yazılamadı: \(err.localizedDescription)")
            } else {
              session.alertMessage = "Etiket yazıldı ✓"
              self.finish(true)
              session.invalidate()
            }
          }
        @unknown default:
          self.hata(session, "Etiket yazılamadı")
        }
      }
    }
  }

  private func hata(_ session: NFCNDEFReaderSession, _ mesaj: String) {
    finish(FlutterError(code: "WRITE_FAILED", message: mesaj, details: nil))
    session.invalidate(errorMessage: mesaj)
  }
}
