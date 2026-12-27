// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Short Turkish names for the emoji and symbols people meet most often. Everything else is read by its kind ("emoji", "simge"),
/// so the table can stay small. Keys carry no variation selector and no skin tone.
enum SymbolNames {
    static let table: [String: String] = {
        var names: [String: String] = [:]
        for line in lines.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            for sign in parts[0].split(separator: "|") { names[String(sign)] = String(parts[1]) }
        }
        return names
    }()

    private static let lines = """
    😀|😃 neşeli yüz
    😄|😁 gülen yüz
    😂|🤣 gülmekten ağlayan yüz
    😅 terleyerek gülen yüz
    🙂|😊|☺ gülümseyen yüz
    😉 göz kırpan yüz
    😍 kalp gözlü yüz
    🥰 kalplerle gülümseyen yüz
    😘 öpücük gönderen yüz
    😎 güneş gözlüklü yüz
    🤔 düşünen yüz
    🤗 sarılan yüz
    🙄 göz deviren yüz
    😐 ifadesiz yüz
    😴 uyuyan yüz
    😢 ağlayan yüz
    😭 hüngür hüngür ağlayan yüz
    😔|😞|☹ üzgün yüz
    🥺 yalvaran yüz
    😡|😠 kızgın yüz
    😱 korkudan bağıran yüz
    😳 kızarmış yüz
    🥳 kutlama yapan yüz
    🤦 yüzünü eliyle kapatan kişi
    🤷 omuz silken kişi
    👍 beğeni işareti
    👎 beğenmeme işareti
    👏 alkış
    🙏 birleşmiş eller
    🙌 havaya kalkmış eller
    👌 tamam işareti
    ✌ zafer işareti
    💪 güçlü kol
    👋 el sallama
    🤝 el sıkışma
    👉 sağı gösteren el
    👇 aşağıyı gösteren el
    👀 gözler
    ❤ kırmızı kalp
    🧡 turuncu kalp
    💛 sarı kalp
    💚 yeşil kalp
    💙 mavi kalp
    💜 mor kalp
    🖤 siyah kalp
    🤍 beyaz kalp
    ♥ kalp
    💕|💖|💗 kalpler
    💔 kırık kalp
    🎉|🎊 konfeti
    🎂 doğum günü pastası
    🎁 hediye
    🎈 balon
    🔥 ateş
    ✨ parıltı
    ⭐|🌟 yıldız
    💯 yüz puan
    🌹 gül
    🌸|🌺 çiçek
    💐 çiçek buketi
    ☀|🌞 güneş
    🌙 ay
    ☕ sıcak içecek
    ⚽ futbol topu
    🏆 kupa
    🎵|🎶|♪ müzik notası
    📷|📸 fotoğraf makinesi
    📞|☎ telefon
    📱 cep telefonu
    📍 konum işareti
    📌 raptiye
    🔔 zil
    🔗 bağlantı
    💡 ampul
    ⏰ çalar saat
    ✅|☑ onay kutusu
    ❌|✖|✕ çarpı işareti
    ⚠ uyarı işareti
    ❗ ünlem işareti
    ❓ soru işareti
    ➡ sağ ok
    ⬅ sol ok
    ⬆ yukarı ok
    ⬇ aşağı ok
    ▶|► sağ üçgen
    ◀|◄ sol üçgen
    ▲ yukarı üçgen
    ▼ aşağı üçgen
    ●|⚫|🔴 dolu daire
    ○|⚪ boş daire
    ■|▪|⬛ dolu kare
    □|▫|⬜|☐ boş kare
    ‐|‑ tire
    · orta nokta
    ‘ tek tırnak aç
    ‚ alt tek tırnak
    „ alt tırnak
    ¿ ters soru işareti
    ¡ ters ünlem işareti
    ‰ binde
    ≈ yaklaşık eşittir
    ∞ sonsuz
    √ karekök
    ½ yarım
    ¼ çeyrek
    ¾ dörtte üç
    ² kare
    ³ küp
    № numara işareti
    ¢ sent
    ₽ ruble
    ₿ bitcoin
    ß eszet
    π pi
    µ|μ mü
    Ω|ω omega
    α alfa
    β beta
    Δ|δ delta
    """

    /// Name of a sign outside `SpokenSymbols.symbols`, nil when it is neither in the table nor an emoji.
    static func name(for sign: Character) -> String? {
        let scalars = sign.unicodeScalars
        // The first part of a joined emoji names it well enough; variation selectors and skin tones do not change the name.
        let core = Array(scalars.prefix { $0 != "\u{200D}" }).filter { $0 != "\u{FE0F}" && $0 != "\u{FE0E}" && $0 != "\u{20E3}" && !(0x1F3FB...0x1F3FF).contains($0.value) }
        if let known = table[String(String.UnicodeScalarView(core))] { return known }
        if core.count == 1, core.count < scalars.count, let plain = SpokenSymbols.name(for: Character(core[0])) { return plain }   // "©️", keycaps
        let letters = scalars.compactMap { (0x1F1E6...0x1F1FF).contains($0.value) ? Unicode.Scalar($0.value - 0x1F1E6 + 65) : nil }
        if letters.count == 2 {
            let code = String(String.UnicodeScalarView(letters))
            return code == "TR" ? "Türk bayrağı" : Locale(identifier: "tr").localizedString(forRegionCode: code).map { "\($0) bayrağı" } ?? "bayrak"
        }
        let isEmoji = scalars.contains { $0 == "\u{FE0F}" || $0.properties.isEmojiPresentation || $0.properties.isEmojiModifierBase }
        return isEmoji ? "emoji" : nil
    }
}
