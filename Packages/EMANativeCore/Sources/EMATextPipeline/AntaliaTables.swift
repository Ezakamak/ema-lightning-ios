// SPDX-License-Identifier: Apache-2.0
// Tables of the Antalia-2 Mini 1.0.1 text front end (PatientDesk AI, Apache-2.0), copied from `alt/antalia-frontend.js`.
// See App/Resources/EMA/licenses/antalia-mini-NOTICE.md.

enum AntaliaTables {
    static let addressWords: [String: String] = [
        "www": "dabılyu dabılyu dabılyu",
        "com": "kom",
        "net": "net",
        "org": "org",
        "gov": "gov",
        "info": "info",
        "gmail": "cimeyl",
        "hotmail": "hotmeyl",
        "outlook": "autluk",
        "yahoo": "yahu",
        "icloud": "ayklaud"
    ]
    static let capsLexicon: [String: String] = [
        "MR": "emar", "SMS": "esemes", "NTV": "entivi", "YÖK": "yök", "BİM": "bim", "ŞOK": "şok", "COVID": "kovid",
        "MEB": "meb", "İTÜ": "itü", "IBAN": "iban", "İETT": "ietete", "ALO": "alo", "MİT": "mit", "OK": "okey",
        "TSH": "teseha", "MHRS": "meharese", "HES": "hes",
        "CEO": "siio", "PR": "piar", "DJ": "dijey", "TV": "tivi", "FBI": "efbiay", "CNN": "sienen", "VIP": "viaypi",
        "HD": "heyçdi"
    ]
    static let letterNames: [String: String] = [
        "A": "a", "B": "be", "C": "ce", "Ç": "çe", "D": "de", "E": "e", "F": "fe", "G": "ge", "Ğ": "yumuşak ge", "H": "he", "I": "ı",
        "İ": "i", "J": "je", "K": "ke", "L": "le", "M": "me", "N": "ne", "O": "o", "Ö": "ö", "P": "pe", "R": "re", "S": "se", "Ş": "şe",
        "T": "te", "U": "u", "Ü": "ü", "V": "ve", "Y": "ye", "Z": "ze", "Q": "kü", "W": "dabılyu", "X": "iks"
    ]
    static let ordinals: [String: String] = [
        "bir": "birinci", "iki": "ikinci", "üç": "üçüncü", "dört": "dördüncü", "beş": "beşinci", "altı": "altıncı",
        "yedi": "yedinci", "sekiz": "sekizinci", "dokuz": "dokuzuncu", "on": "onuncu", "yirmi": "yirminci", "otuz": "otuzuncu",
        "kırk": "kırkıncı", "elli": "ellinci", "altmış": "altmışıncı", "yetmiş": "yetmişinci", "seksen": "sekseninci",
        "doksan": "doksanıncı", "yüz": "yüzüncü", "bin": "bininci", "milyon": "milyonuncu", "milyar": "milyarıncı"
    ]
    static let englishLetters: [String: String] = [
        "A": "ey", "B": "bi", "C": "si", "D": "di", "E": "i", "F": "ef", "G": "ci", "H": "eyç", "I": "ay", "J": "cey",
        "K": "key", "L": "el", "M": "em", "N": "en", "O": "o", "P": "pi", "Q": "kyu", "R": "ar", "S": "es", "T": "ti",
        "U": "yu", "V": "vi", "W": "dabılyu", "X": "eks", "Y": "vay", "Z": "zi"
    ]
    static let abbreviations: [(String, String)] = [
        ("dr.", "doktor"), ("prof.", "profesör"), ("vb.", "ve benzeri"), ("vs.", "vesaire"), ("örn.", "örneğin"),
        ("no.", "numara"), ("mg", "miligram"), ("kg", "kilogram"), ("gr", "gram"), ("km", "kilometre"),
        ("cm", "santimetre"), ("mm", "milimetre"), ("lt", "litre"), ("ml", "mililitre"), ("kb", "kilobayt"),
        ("mb", "megabayt"), ("gb", "gigabayt"), ("tb", "terabayt"), ("tl", "lira"),
        ("doç.", "doçent"), ("uzm.", "uzman"), ("op.", "operatör"), ("yrd.", "yardımcı"),
        ("öğr. üyesi", "öğretim üyesi"), ("öğr. gör.", "öğretim görevlisi"), ("dt.", "diş hekimi"),
        ("dyt.", "diyetisyen"), ("psk.", "psikolog"), ("fzt.", "fizyoterapist"), ("hemş.", "hemşire"),
        ("ecz.", "eczacı"), ("av.", "avukat"), ("müh.", "mühendis"), ("hz.", "hazreti"), ("bkz.", "bakınız"),
        ("vd.", "ve diğerleri"),
        ("mah.", "mahallesi"), ("cad.", "caddesi"), ("cd.", "caddesi"), ("sok.", "sokak"), ("sk.", "sokak"),
        ("bul.", "bulvarı"), ("blv.", "bulvarı"), ("apt.", "apartmanı"), ("ltd. şti.", "limited şirketi"),
        ("şti.", "şirketi")
    ]
    static let numberUnits: [(String, String)] = [
        ("m", "metre"), ("g", "gram"), ("cc", "sisi"), ("mcg", "mikrogram"), ("μg", "mikrogram"), ("IU", "ünite"),
        ("kcal", "kilokalori"), ("mmHg", "milimetre cıva"), ("dk", "dakika"), ("sn", "saniye"), ("sa", "saat"),
        ("ms", "milisaniye"), ("dl", "desilitre")
    ]
    static let weekdays: [(String, String)] = [
        ("Pzt", "pazartesi"), ("Sal", "salı"), ("Çar", "çarşamba"), ("Per", "perşembe"), ("Cum", "cuma"),
        ("Cmt", "cumartesi"), ("Paz", "pazar")
    ]
    static let beforeAWord: Set<String> = [
        "doç.", "uzm.", "op.", "yrd.", "dt.", "dyt.", "psk.", "fzt.", "hemş.", "ecz.", "av.", "müh.", "hz.", "mah.",
        "cad.", "cd.", "sok.", "sk.", "bul.", "blv.", "apt."
    ]
    static let ordinalHeads = "Dünya|Lig|Ordu|Kolordu|Tümen|Dönem|Meclis|Kurultay|Kongre|Uluslararası|Ulusal|Olağan|Olağanüstü|Geleneksel|Yıl|Yüzyıl|Sınıf|Kat|Blok|Etap|Bölge|Asliye|Ağır|Sulh|İcra|Aile|Selim|Murat|Murad|Mehmet|Mehmed|Mahmut|Mahmud|Ahmet|Ahmed|Osman|Bayezid|Beyazıt|Süleyman|Mustafa|Abdülhamid|Abdülmecid|Louis|Henry|Napolyon"
}
