import Foundation
import AppIntents

// Siri / Kısayollar / Eylem Düğmesi / Arkaya Dokunma: "MobilDiafon kapıyı aç"
// Uygulama açılmadan çalışır; uygulamanın giriş token'ını kullanır (Flutter SharedPreferences
// -> UserDefaults "flutter.nfc_auth_token"). Kilitliyken önce Face ID / şifre istenir.

@available(iOS 16.0, *)
private enum KapiServis {
  static let base = "https://mobildiafon.com/api"

  static var token: String? {
    let t = UserDefaults.standard.string(forKey: "flutter.nfc_auth_token")
    return (t?.isEmpty ?? true) ? nil : t
  }

  struct Kapi: Decodable {
    let id: String
    let name: String
    let buildingName: String?
  }

  static func kapilar() async throws -> [Kapi] {
    guard let tok = token else { throw KapiHata.girisYok }
    var r = URLRequest(url: URL(string: base + "/door/my-doors")!)
    r.timeoutInterval = 12
    r.setValue("Bearer " + tok, forHTTPHeaderField: "Authorization")
    let (data, resp) = try await URLSession.shared.data(for: r)
    if (resp as? HTTPURLResponse)?.statusCode == 401 { throw KapiHata.oturum }
    struct Cevap: Decodable { let doors: [Kapi]? }
    let liste = (try? JSONDecoder().decode(Cevap.self, from: data))?.doors ?? []
    // Son açılan kapı en üstte
    let d = UserDefaults.standard
    return liste.sorted { d.double(forKey: "kapi_son_" + $0.id) > d.double(forKey: "kapi_son_" + $1.id) }
  }

  static func ac(_ id: String) async throws -> String {
    guard let tok = token else { throw KapiHata.girisYok }
    var r = URLRequest(url: URL(string: base + "/door/open")!)
    r.httpMethod = "POST"
    r.timeoutInterval = 15
    r.setValue("application/json", forHTTPHeaderField: "Content-Type")
    r.setValue("Bearer " + tok, forHTTPHeaderField: "Authorization")
    r.httpBody = try JSONSerialization.data(withJSONObject: ["doorId": id])
    let (data, resp) = try await URLSession.shared.data(for: r)
    if (resp as? HTTPURLResponse)?.statusCode == 401 { throw KapiHata.oturum }
    let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    if (j["success"] as? Bool) == true {
      UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "kapi_son_" + id)
      return "ok"
    }
    throw KapiHata.sunucu((j["message"] as? String) ?? "Kapı açılamadı")
  }
}

@available(iOS 16.0, *)
private enum KapiHata: Error, CustomLocalizedStringResourceConvertible {
  case girisYok, oturum, kapiYok
  case sunucu(String)

  var localizedStringResource: LocalizedStringResource {
    switch self {
    case .girisYok: return "Önce MobilDiafon uygulamasına giriş yapın."
    case .oturum: return "Oturum süresi doldu. MobilDiafon uygulamasını açıp tekrar giriş yapın."
    case .kapiYok: return "Açabileceğiniz, rölesi bağlı bir kapı yok."
    case .sunucu(let m): return "\(m)"
    }
  }
}

@available(iOS 16.0, *)
struct KapiEntity: AppEntity {
  static var typeDisplayRepresentation: TypeDisplayRepresentation = "Kapı"
  static var defaultQuery = KapiQuery()

  let id: String
  let ad: String
  let bina: String

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(ad)", subtitle: "\(bina)")
  }
}

@available(iOS 16.0, *)
struct KapiQuery: EntityQuery {
  private func hepsi() async throws -> [KapiEntity] {
    try await KapiServis.kapilar().map { KapiEntity(id: $0.id, ad: $0.name, bina: $0.buildingName ?? "") }
  }
  func entities(for identifiers: [String]) async throws -> [KapiEntity] {
    try await hepsi().filter { identifiers.contains($0.id) }
  }
  func suggestedEntities() async throws -> [KapiEntity] {
    try await hepsi()
  }
}

@available(iOS 16.0, *)
struct KapiAcIntent: AppIntent {
  static var title: LocalizedStringResource = "Kapıyı Aç"
  static var description = IntentDescription("MobilDiafon ile binanızın kapısını açar.")
  static var openAppWhenRun = false
  // Kilitli telefonda kapı açılmasın: önce Face ID / şifre
  static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

  @Parameter(title: "Kapı", requestValueDialog: "Hangi kapıyı açalım?")
  var kapi: KapiEntity?

  static var parameterSummary: some ParameterSummary {
    Summary("\(\.$kapi) kapısını aç")
  }

  func perform() async throws -> some IntentResult & ProvidesDialog {
    var secilen = kapi
    if secilen == nil {
      let l = try await KapiServis.kapilar()
      if l.isEmpty { throw KapiHata.kapiYok }
      if l.count == 1 {
        secilen = KapiEntity(id: l[0].id, ad: l[0].name, bina: l[0].buildingName ?? "")
      } else {
        // Birden çok kapı: Siri / Kısayollar listeden sordurur
        secilen = try await $kapi.requestDisambiguation(
          among: l.map { KapiEntity(id: $0.id, ad: $0.name, bina: $0.buildingName ?? "") },
          dialog: "Hangi kapıyı açalım?")
      }
    }
    guard let k = secilen else { throw KapiHata.kapiYok }
    _ = try await KapiServis.ac(k.id)
    return .result(dialog: "\(k.ad) açıldı.")
  }
}

@available(iOS 16.0, *)
struct MobilDiafonKisayollar: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: KapiAcIntent(),
      phrases: [
        "\(.applicationName) kapıyı aç",
        "\(.applicationName) ile kapıyı aç",
        "\(.applicationName) kapı aç",
        "\(.applicationName) kapıyı açar mısın",
      ]
    )
  }
}
