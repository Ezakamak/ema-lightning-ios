// SPDX-License-Identifier: Apache-2.0
// Enpe AI TTS ("Turbo6", Turkish flow-matching TTS + Vocos vocoder) inference pipeline for EMA Lightning iOS.
//
// Adapted from the reference browser demo of Enpeai/enpe-ai-tts (HF Space Enpeai/enpe-ai-tts-demo, Apache-2.0):
// text normalisation, sentence splitting, duration expansion, sway-sampled Euler flow matching, Vocos ISTFT.
// Modified for EMA Lightning iOS: numbers, dates, amounts and abbreviations are written out before sentences are split, no CDN / cache / download code (models are served from the local loopback server),
// the onnxruntime module is injected (so the same code is tested in Node), a seeded random generator makes renders
// reproducible, user pronunciations are applied before normalisation, and the 24 kHz output is converted to 48 kHz
// (the rate every EMA recording, stitcher and exporter in this app uses).
// Model: Apache-2.0, Vocos vocoder: MIT. See licenses/enpe-ai-tts-* in this folder.

export const SOURCE_RATE = 24000;
export const RATE = 48000;
export const VOICES = ["kadin_1", "kadin_2", "kadin_3", "kadin_4", "erkek_1", "erkek_2", "erkek_3", "erkek_4", "erkek_5"];

const N_FFT = 1024, HOP = 256, N_BINS = 513, N_MELS = 100;
const MAX_SENTENCE = 165;
const SENTENCE_GAP_SECONDS = 0.22;

// ---------- Turkish automatic punctuation (reference demo "Smart Auto-Punctuation") ----------
const Q_END_RE = /\b(mı|mi|mu|mü|mısın|misin|musun|müsün|mıyım|miyim|muyum|müyüm|mısınız|misiniz|musunuz|müsünüz|mıdır|midir|mudur|müdür|mıydı|miydi|muydu|müydü|acaba|nasıl|neden|niçin|niye|nerede|nereye|nereden|kim|kime|kimi|kimde|kaç|kaça|hangi|hangisi|ne zaman|sence|sizce)\s*$/i;
const EXCL_SHORT_RE = /^(merhaba|selam|günaydın|iyi akşamlar|iyi geceler|harika|süper|tebrikler|yaşasın|dikkat|eyvah)$/i;
const STARTERS_RE = /^(merhaba|selam|günaydın|iyi akşamlar|bence|aslında|açıkçası|kısacası|özetle|öncelikle|son olarak|tabii|elbette|evet|hayır|mesela|örneğin)\s+(?=[a-zçğıöşüA-ZÇĞİÖŞÜ])/i;
const CONJ_BEFORE_RE = /([^,.;:!?])\s+\b(ama|fakat|lakin|ancak|çünkü|oysa|oysaki|yoksa|gerçi|halbuki|üstelik|ayrıca|dolayısıyla|mesela|örneğin)\b/gi;
const Q_MID_RE = /\b(nasıl|mı|mi|mu|mü|mısın|misin|musun|müsün)\s+(bence|aslında|çünkü|ama|fakat|ancak|evet|hayır)\b/gi;

export function autoPunctuateTr(raw) {
  return String(raw || "").split(/\r?\n+/).map((line) => {
    let s = line.trim().replace(/\s+/g, " ");
    if (!s) return "";
    const hasPunc = /[.,!?;:]/.test(s);
    s = s.replace(STARTERS_RE, "$1, ");
    s = s.replace(Q_MID_RE, "$1? $2");
    s = s.replace(CONJ_BEFORE_RE, "$1, $2");
    if (!hasPunc) {
      const words = s.split(" ");
      if (words.length >= 14) {
        for (let i = 11; i < words.length - 3; i += 11) if (!/[.,!?;:]$/.test(words[i])) words[i] += ",";
        s = words.join(" ");
      }
    }
    if (!/[.!?…]$/.test(s)) {
      if (Q_END_RE.test(s)) s += "?";
      else if (EXCL_SHORT_RE.test(s)) s += "!";
      else s += ".";
    }
    return s;
  }).filter(Boolean).join("\n");
}

// ---------- Turkish normalisation (numbers, abbreviations, circumflex words) ----------
const ONES = ["", "bir", "iki", "üç", "dört", "beş", "altı", "yedi", "sekiz", "dokuz"];
const TENS = ["", "on", "yirmi", "otuz", "kırk", "elli", "altmış", "yetmiş", "seksen", "doksan"];
const HAT = {
  "harika": "hârika", "harikalar": "hârikalar", "harikaydı": "hârikaydı", "hikaye": "hikâye", "hikayesi": "hikâyesi",
  "rüzgar": "rüzgâr", "rüzgarı": "rüzgârı", "kağıt": "kâğıt", "mekan": "mekân", "imkan": "imkân", "imkansız": "imkânsız",
  "kamil": "kâmil", "katip": "kâtip", "kabus": "kâbus", "dükkan": "dükkân", "zeka": "zekâ", "lazım": "lâzım",
  "ahlak": "ahlâk", "istiklal": "istiklâl", "inkar": "inkâr", "hakim": "hâkim", "mahkum": "mahkûm", "malum": "malûm",
  "sükunet": "sükûnet", "şahane": "şâhane",
};
const HAT_RE = new RegExp(
  `(^|[^a-zçğıöşüâîû])(${Object.keys(HAT).sort((a, b) => b.length - a.length).join("|")})(?=[^a-zçğıöşüâîû]|$)`, "g");

function below1000(n) {
  const parts = [], h = Math.floor(n / 100), r = n % 100;
  if (h === 1) parts.push("yüz"); else if (h > 1) parts.push(ONES[h] + " yüz");
  const t = Math.floor(r / 10), o = r % 10;
  if (t) parts.push(TENS[t]);
  if (o) parts.push(ONES[o]);
  return parts.join(" ");
}
function smallNumber(n) {
  if (!n) return "sıfır";
  const parts = [];
  let rem = n;
  for (const [scale, name] of [[1e9, "milyar"], [1e6, "milyon"], [1e3, "bin"], [1, ""]]) {
    const q = Math.floor(rem / scale);
    rem %= scale;
    if (!q) continue;
    parts.push(scale === 1000 && q === 1 ? "bin" : (below1000(q) + (name ? " " + name : "")).trim());
  }
  return parts.join(" ");
}
/// A string of digits of any length. No digit is lost: leading zeros are spoken ("0532") and more than 12 digits are read one by one.
export function numberToWords(digits) {
  const rest = digits.replace(/^0+/, "");
  if (rest.length > 12) return [...digits].map((d) => (d === "0" ? "sıfır" : ONES[Number(d)])).join(" ");
  const zeros = Array(digits.length - rest.length).fill("sıfır");
  return [...zeros, ...(rest ? [smallNumber(Number(rest))] : [])].join(" ");
}
const fractionToWords = (f) => (/^0+$/.test(f) ? "sıfır" : numberToWords(f));
const decimalToWords = (whole, separator, fraction) =>
  numberToWords(whole) + (fraction === undefined ? "" : (separator === "." ? " nokta " : " virgül ") + fractionToWords(fraction));

const ORDINAL = {
  sıfır: "sıfırıncı", bir: "birinci", iki: "ikinci", üç: "üçüncü", dört: "dördüncü", beş: "beşinci", altı: "altıncı", yedi: "yedinci",
  sekiz: "sekizinci", dokuz: "dokuzuncu", on: "onuncu", yirmi: "yirminci", otuz: "otuzuncu", kırk: "kırkıncı", elli: "ellinci",
  altmış: "altmışıncı", yetmiş: "yetmişinci", seksen: "sekseninci", doksan: "doksanıncı", yüz: "yüzüncü", bin: "bininci",
  milyon: "milyonuncu", milyar: "milyarıncı",
};
const ordinalToWords = (digits) => numberToWords(digits).replace(/\S+$/, (last) => ORDINAL[last]);

const MONTHS = ["ocak", "şubat", "mart", "nisan", "mayıs", "haziran", "temmuz", "ağustos", "eylül", "ekim", "kasım", "aralık"];
function dateToWords(original, day, month, year) {
  const d = Number(day), m = Number(month);
  return d >= 1 && d <= 31 && m >= 1 && m <= 12 ? `${smallNumber(d)} ${MONTHS[m - 1]} ${numberToWords(year)}` : original;
}

const TITLES = {
  dr: "doktor", prof: "profesör", doç: "doçent", yrd: "yardımcı", av: "avukat", örn: "örneğin", no: "numara", bkz: "bakınız",
  mah: "mahallesi", cad: "caddesi", bulv: "bulvarı", apt: "apartmanı",
};
const CURRENCY = { "₺": ["lira", "kuruş"], TL: ["lira", "kuruş"], $: ["dolar", "sent"], USD: ["dolar", "sent"], "€": ["avro", "sent"],
  EUR: ["avro", "sent"], "£": ["sterlin", "peni"], GBP: ["sterlin", "peni"] };
/// "TL'ye" is written for "te le"; the word read here is "lira", which takes back vowels: "lira'ya".
const liraSuffix = (suffix) => (suffix ? "'" + suffix.replace(/[eiüö]/g, (c) => ({ e: "a", i: "ı", ü: "u", ö: "o" })[c]) : "");
function moneyToWords(whole, separator, fraction, code, suffix) {
  const [unit, subunit] = CURRENCY[code];
  const ending = code === "TL" ? liraSuffix(suffix) : suffix ? "'" + suffix : "";
  if (fraction !== undefined && fraction.length <= 2 && !ending) {
    const cents = Number(fraction.padEnd(2, "0"));
    return `${numberToWords(whole)} ${unit}${cents ? ` ${smallNumber(cents)} ${subunit}` : ""}`;
  }
  return `${decimalToWords(whole, separator, fraction)} ${unit}${ending}`;
}

const UNITS = {
  "mmHg": "milimetre cıva", "kcal": "kilokalori", "cal": "kalori", "mcg": "mikrogram", "µg": "mikrogram", "μg": "mikrogram",
  "mg": "miligram", "kg": "kilogram", "gr": "gram", "g": "gram", "ml": "mililitre", "mL": "mililitre",
  "cl": "santilitre", "cL": "santilitre", "dl": "desilitre", "dL": "desilitre", "lt": "litre", "Lt": "litre",
  "l": "litre", "L": "litre", "km2": "kilometrekare", "km²": "kilometrekare", "cm2": "santimetrekare", "cm²": "santimetrekare",
  "cm3": "santimetreküp", "cm³": "santimetreküp", "mm2": "milimetrekare", "mm²": "milimetrekare", "m2": "metrekare", "m²": "metrekare",
  "m3": "metreküp", "m³": "metreküp", "mm": "milimetre", "cm": "santimetre", "km": "kilometre", "m": "metre",
  "cc": "cece", "KB": "kilobayt", "MB": "megabayt", "GB": "gigabayt", "TB": "terabayt", "kWh": "kilovatsaat",
  "kW": "kilovat", "W": "vat", "mV": "milivolt", "V": "volt", "mAh": "miliampersaat", "kHz": "kilohertz",
  "MHz": "megahertz", "GHz": "gigahertz", "Hz": "hertz", "dB": "desibel", "IU": "ünite", "°C": "santigrat derece",
  "°F": "fahrenhayt derece", "°": "derece", "ms": "milisaniye", "sn": "saniye", "dk": "dakika", "sa": "saat",
};
/// Units that are only read as such after a slash: "m/s", "mg/gün".
const PER_UNITS = { ...UNITS, saat: "saat", gün: "gün", h: "saat", s: "saniye", min: "dakika" };
const byLength = (list) => list.sort((a, b) => b.length - a.length).join("|");
const PER = `(?:${byLength(Object.keys(PER_UNITS))})`;
const UNIT_RE = new RegExp(`([0-9])[ \\t\u00a0]*(${byLength(Object.keys(UNITS))})((?:/${PER})*)(?![\\p{L}\\p{N}])(?:\\.(?=\\s+\\p{Ll}))?`, "gu");
/// Without a number ("kaç kg", "m2 fiyatı") only the units that cannot be another word.
const FREE_UNIT_RE = new RegExp(`(?<![\\p{L}\\p{N}])(km2|km²|cm2|cm²|cm3|cm³|m2|m²|m3|m³|mmHg|kcal|mcg|mg|kg|ml|mL|cm|km|GB|kWh|kW|kHz|MHz|GHz|°C)((?:/${PER})*)(?![\\p{L}\\p{N}])(?:\\.(?=\\s+\\p{Ll}))?`, "gu");
const PRICE_PER_RE = new RegExp(`(TL|[₺$€£](?:[ \\t]*[0-9]+(?:[.,][0-9]+)*)?)/(${PER})(?![\\p{L}\\p{N}])`, "gu");
const unitToWords = (unit, per) => UNITS[unit] + per.split("/").slice(1).map((u) => " bölü " + PER_UNITS[u]).join("");

const ADDRESS_SIGNS = { ".": " nokta ", "/": " bölü ", "-": " tire ", "_": " alt çizgi ", "@": " et işareti ", "+": " artı ", "=": " eşittir ",
  "&": " ve ", "?": " soru işareti ", "#": " diyez ", ":": " " };
/// E-mail and web addresses are one word: their dots do not end a sentence. Punctuation after the address stays outside.
function addressToWords(address) {
  const [, body, end] = address.match(/^(.*?)([.:?…]*)$/su);
  return body.replace(/^https?:\/\//, "").replace(/\/$/, "").toLowerCase().replace(/[./\-_@+=&?#:]/g, (c) => ADDRESS_SIGNS[c]) + end;
}

const ROMAN = { I: 1, V: 5, X: 10 };
const romanValue = (roman) => [...roman].reduce((sum, c, i) => sum + (ROMAN[c] < (ROMAN[roman[i + 1]] ?? 0) ? -ROMAN[c] : ROMAN[c]), 0);

/// Writes numbers, dates, amounts and abbreviations as words. This runs on the whole text BEFORE punctuation is added and
/// sentences are split: the dots in "1.250,75", "12.05.2026", "3. kat" and "Dr." do not end a sentence.
/// The rules and their order are mirrored by EnpeText.swift (the speech extension); change both together.
export function spellOutTr(raw) {
  let s = String(raw || "").normalize("NFC").replace(/[’‘]/g, "'").replace(/−/g, "-");
  // Long runs of blanks or digits would make the patterns below slow.
  s = s.replace(/[ \t\u00a0]{2,}/g, " ").replace(/[0-9]{40,}/g, (n) => ` ${numberToWords(n)} `);
  // Addresses.
  s = s.replace(/(?<![\p{L}\p{N}._+-])[\p{L}\p{N}._+-]+@[\p{L}\p{N}-]+(?:\.[\p{L}\p{N}-]+)+/gu, addressToWords);
  s = s.replace(/(?<![\p{L}\p{N}@._-])(?:(?:https?:\/\/|www\.)[^\s,;!()"'<>]+|(?:[\p{L}\p{N}-]+\.)+(?:com|net|org|edu|gov|tr|io|ai)(?![\p{L}\p{N}-])(?:\/[^\s,;!()"'<>]*)?)/gu, addressToWords);
  s = s.replace(/@(?=[\p{L}\p{N}])/gu, " et işareti ");
  // Abbreviations. A title never ends a sentence; "vb." and "vs." do when a capital letter or nothing follows.
  s = s.replace(/(?<![\p{L}\p{N}])T\.\s?C\./gu, "te ce");
  s = s.replace(/(?<![\p{L}\p{N}])M\.\s?Ö\.\s*/gu, "milattan önce ").replace(/(?<![\p{L}\p{N}])M\.\s?S\.\s*/gu, "milattan sonra ");
  s = s.replace(/(?<![\p{L}\p{N}])[öÖ]ğr\.\s*[gG]ör\.\s*/gu, "öğretim görevlisi ").replace(/(?<![\p{L}\p{N}])[öÖ]ğr\.\s*(?=[üÜ]ye)/gu, "öğretim ");
  s = s.replace(/(?<![\p{L}\p{N}])(?:Sn|(?<![0-9][ \t]{0,3})sn)\.\s*(?=\p{Lu})/gu, "sayın ");
  s = s.replace(/(?<=[0-9]\.?[ \t]?)(?:([sS]ok|SOK)|[cC]ad|CAD)\.[ \t]*/g, (_, street) => (street ? " sokak " : " cadde "));
  s = s.replace(/(?<![\p{L}\p{N}])(dr|prof|doç|yrd|av|örn|no|bkz|mah|cad|bulv|apt)\.[ \t]*/giu, (_, a) => TITLES[a.toLowerCase()] + " ");
  s = s.replace(/(?<![\p{L}\p{N}])[nN]o(?=\s*:?\s*[0-9])/gu, "numara");
  // "Gül Sok. No: 5" is a street; "Fişi prize sok." is a verb.
  s = s.replace(/(?<=[\p{L}\p{N}][.)]?[ \t])(?:Sok|SOK)\.[ \t]*|(?<![\p{L}\p{N}])sok\.[ \t]*(?=(?:[nN]umara|[0-9]))/gu, "sokağı ");
  s = s.replace(/(?<![\p{L}\p{N}])[tT]el\.?(?=\s*:?\s*[0-9])/gu, "telefon").replace(/(?<![\p{L}\p{N}'])s\.[ \t]*(?=[0-9])/gu, "sayfa ");
  // "II. Selim", "XX. yüzyıl" are ordinals. A single I, V or X is one only before a word that is counted; else it is an initial.
  s = s.replace(/(?<![\p{L}\p{N}.])(?:(X{1,3}(?:IX|IV|VI{0,3}|I{1,3})|X{2,3}|IX|IV|VI{1,3}|I{2,3})\.(?=\s+\p{L})|([IVX])\.(?=\s+(?:\p{Ll}|(?:Dünya|Cadde|Sokak|Kat|Sınıf|Bölüm|Madde|Yıl|Yüzyıl|Ordu|Lig|Cilt|Kısım|Ünite|Murat|Mehmet|Mahmut|Selim|Ahmet|Osman|Mustafa|Süleyman|Bayezid|Beyazıt)(?!\p{L}))))/gu,
    (_, many, one) => ordinalToWords(String(romanValue(many ?? one))));
  // Initials: "M. Kemal", "H. pylori", "A.B.D. gitti".
  s = s.replace(/(?<![\p{L}\p{N}'])(\p{Lu})\.[ \t]*(?=\p{L})/gu, "$1 ");
  s = s.replace(/(?<![\p{L}\p{N}])Rh[ \t]*(?:\(([+-])\)|([+-])(?![\p{L}\p{N}]))/gu, (_, a, b) => "re he " + ((a ?? b) === "+" ? "pozitif" : "negatif"));
  s = s.replace(/(?<![\p{L}\p{N}])Rh(?!\p{L})/gu, "re he");
  const etc = (a) => (/s$/i.test(a) ? "vesaire" : "ve benzeri");
  s = s.replace(/(?<![\p{L}\p{N}])([vV][bsBS])\.(?=\s*(?:$|\n)|\s+\p{Lu})/gu, (_, a) => etc(a) + ".");
  s = s.replace(/(?<![\p{L}\p{N}])([vV][bsBS])\.(?=[\p{L}\p{N}])/gu, (_, a) => etc(a) + " ");
  s = s.replace(/(?<![\p{L}\p{N}])([vV][bsBS])\./gu, (_, a) => etc(a));
  // Numbers written together with a word: "5'inci", "3üncü", then "5kg", "A4".
  s = s.replace(/(?<![0-9.,])([0-9]+)'?(?:[iıuü]nc|nc)[iıuü]/g, (_, n) => ordinalToWords(n));
  // Units, "2x1", "3 + 4 = 7".
  s = s.replace(/([0-9][ \t\u00a0]*(?:[mck]?m)?)[ \t\u00a0]*[xX×][ \t\u00a0]*(?=[0-9])/g, "$1 çarpı ").replace(/×/g, " çarpı ");
  s = s.replace(/(?<![0-9.,–-])([0-9]+(?:[.,][0-9]+)*(?:[ \t]*[–-][ \t]*[0-9]+(?:[.,][0-9]+)*)?)[ \t\u00a0]*(?:(km\/(?:saat|sa|h))|m\/(?:sn|s))(?![\p{L}\p{N}'\/])/gu,
    (_, number, hourly) => (hourly ? `saatte ${number} kilometre` : `saniyede ${number} metre`));
  s = s.replace(PRICE_PER_RE, (_, price, unit) => `${price} bölü ${PER_UNITS[unit]}`);
  s = s.replace(UNIT_RE, (_, digit, unit, per) => `${digit} ${unitToWords(unit, per)}`).replace(FREE_UNIT_RE, (_, unit, per) => unitToWords(unit, per));
  s = s.replace(/\+(?=[ \t]*[0-9])|(?<=[\p{L}\p{N}][ \t]?)\+(?!\+)/gu, " artı ").replace(/=(?=[ \t]*[0-9])/g, " eşittir ").replace(/(?<=[ \t])&(?=[ \t])/g, "ve");
  s = s.replace(/(?<=\p{L})(?=[0-9])|(?<=[0-9])(?=\p{L})/gu, " ");
  // Dates and times.
  s = s.replace(/(?<![0-9.,])([0-9]{1,2})([./-])([0-9]{1,2})\2([0-9]{4})(?![0-9]|[.,][0-9])/g, (all, d, _, m, y) => dateToWords(all, d, m, y));
  s = s.replace(/(?<![0-9.,-])([0-9]{4})-([0-9]{2})-([0-9]{2})(?![0-9]|[.,-][0-9])/g, (all, y, m, d) => dateToWords(all, d, m, y));
  s = s.replace(/(?<!\p{L})([sS]aat\s+)([01]?[0-9]|2[0-3])\.([0-5][0-9])(?![0-9]|[.,][0-9])/gu, "$1$2:$3");
  s = s.replace(/(?<![0-9])([0-9]{1,2}):([0-9]{2})(?::([0-9]{2}))?(?![0-9])/g, (_, h, m, sec) =>
    smallNumber(Number(h)) + (m === "00" && !sec ? "" : " " + numberToWords(m)) + (sec ? " " + numberToWords(sec) : ""));
  // Grouping separators: 1.250,75 (Turkish), 1,250.75 (English); then lists and versions such as 1,2,3 and 1.2.3.
  s = s.replace(/(?<![0-9.,])[1-9][0-9]{0,2}(?:\.[0-9]{3})+(?![0-9]|\.[0-9])/g, (m) => m.replace(/\./g, ""));
  s = s.replace(/(?<![0-9.,])[1-9][0-9]{0,2}(?:(?:,[0-9]{3})+(?=\.[0-9])|(?:,[0-9]{3}){2,}(?![0-9]|,[0-9]))/g, (m) => m.replace(/,/g, ""));
  s = s.replace(/(?<![0-9.,])[0-9]+(?:,[0-9]+){2,}/g, (m) => m.replace(/,/g, ", "));
  s = s.replace(/(?<![0-9.,])[0-9]+(?:\.[0-9]+){2,}/g, (m) => m.split(".").map((n) => numberToWords(n)).join(" nokta "));
  // Amounts, percentages, negative numbers.
  s = s.replace(/([₺$€£])\s*([0-9]+(?:[.,][0-9]+)?)/g, "$2 $1");
  s = s.replace(/([0-9]+)(?:([.,])([0-9]+))?\s*([₺$€£]|(?:TL|USD|EUR|GBP)(?!\p{L}))(?:'(\p{L}+))?/gu,
    (_, whole, separator, fraction, code, suffix) => moneyToWords(whole, separator, fraction, code, suffix));
  s = s.replace(/(?<![\p{L}\p{N}])TL(?!\p{L})(?:'(\p{L}+))?/gu, (_, suffix) => "lira" + liraSuffix(suffix)).replace(/₺/g, " lira ");
  const percent = (_, whole, separator, fraction) => "yüzde " + decimalToWords(whole, separator, fraction);
  s = s.replace(/%\s*([0-9]+)(?:([.,])([0-9]+))?/g, percent).replace(/([0-9]+)(?:([.,])([0-9]+))?\s*%/g, percent);
  s = s.replace(/(^|[\s(])-(?=[0-9])/g, "$1eksi ");
  s = s.replace(/(?<![0-9.,])([0-9]{1,4})\.(?=(l[iıuü]k)?\p{Ll}*)(?=\p{Ll})/gu, (_, n, suffix) => ordinalToWords(n) + (suffix ? "" : " "));
  // "3. kat" is an ordinal; "Yıl 2020. Sonra" ends a sentence.
  s = s.replace(/(?<![0-9.,])([0-9]{1,4})\.(?=\s+(?:\p{Ll}|(?:Dünya|Cadde|Sokak|Kat|Sınıf|Bölüm|Madde|Yıl|Yüzyıl|Ordu|Lig|Cilt|Kısım|Ünite|Gün|Hafta)(?!\p{L})))/gu,
    (_, n) => ordinalToWords(n));
  s = s.replace(/([0-9]+)([.,])([0-9]+)/g, (_, whole, separator, fraction) => decimalToWords(whole, separator, fraction));
  return s.replace(/[0-9]+/g, (n) => numberToWords(n));
}

/// The characters the model knows, lower-cased, with circumflexes. Numbers and abbreviations are words already (`spellOutTr`).
export function normalizeTr(text) {
  let s = String(text || "").trim().replace(/’/g, "'").replace(/[–—]/g, "-").replace(/…/g, "...");
  s = s.replace(/İ/g, "i").replace(/I/g, "ı").replace(/Â/g, "â").replace(/Î/g, "î").replace(/Û/g, "û").toLowerCase();
  s = s.replace(HAT_RE, (_, p, w) => p + (HAT[w] || w));
  return s.replace(/[^a-zçğıöşüâîû .,!?;:\-']/g, " ").replace(/\s+/g, " ").trim();
}

export function splitSentences(raw, maxChars = MAX_SENTENCE) {
  const out = [];
  for (const line of String(raw || "").split(/\r?\n+/).map((l) => l.trim()).filter(Boolean)) {
    for (let p of (line.match(/[^.!?…]+(?:[.!?…]+)?|[^.!?…]+$/g) || [line])) {
      p = p.trim();
      while (p.length > maxChars) {
        let cut = p.lastIndexOf(", ", maxChars);
        if (cut < 45) cut = p.lastIndexOf(" ", maxChars);
        cut = cut >= 40 ? cut + 1 : maxChars;
        out.push(p.slice(0, cut).trim());
        p = p.slice(cut).trim();
      }
      if (p) out.push(p);
    }
  }
  return out;
}

/// User pronunciation rules ({word, pronunciation}) are plain respellings: whole-word, case-insensitive (Turkish rules).
export function applyPronunciations(text, rules) {
  let out = text;
  for (const rule of rules ?? []) {
    if (typeof rule?.word !== "string" || typeof rule?.pronunciation !== "string" || !rule.word.trim()) continue;
    const escaped = rule.word.trim().replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    const re = new RegExp(`(^|[^\\p{L}\\p{N}])${escaped}(?=[^\\p{L}\\p{N}]|$)`, "giu");
    out = out.replace(re, (_, lead) => lead + rule.pronunciation);
  }
  return out;
}

// ---------- Vocos ISTFT ----------
const HANN = new Float32Array(N_FFT);
for (let n = 0; n < N_FFT; n++) HANN[n] = 0.5 * (1 - Math.cos(2 * Math.PI * n / N_FFT));

function ifft1024(re, im) {
  let j = 0;
  for (let i = 1; i < N_FFT; i++) {
    let b = N_FFT >> 1;
    while (j & b) { j ^= b; b >>= 1; }
    j ^= b;
    if (i < j) { let t = re[i]; re[i] = re[j]; re[j] = t; t = im[i]; im[i] = im[j]; im[j] = t; }
  }
  for (let len = 2; len <= N_FFT; len <<= 1) {
    const h = len >> 1, a = 2 * Math.PI / len, wr = Math.cos(a), wi = Math.sin(a);
    for (let i = 0; i < N_FFT; i += len) {
      let cr = 1, ci = 0;
      for (let k = 0; k < h; k++) {
        const ur = re[i + k], ui = im[i + k], vr = re[i + k + h], vi = im[i + k + h];
        const tr = vr * cr - vi * ci, ti = vr * ci + vi * cr;
        re[i + k] = ur + tr; im[i + k] = ui + ti;
        re[i + k + h] = ur - tr; im[i + k + h] = ui - ti;
        const nr = cr * wr - ci * wi;
        ci = cr * wi + ci * wr; cr = nr;
      }
    }
  }
  for (let i = 0; i < N_FFT; i++) re[i] /= N_FFT;
}

export function istft(mag, cosP, sinP, T) {
  const L = N_FFT + (T - 1) * HOP;
  const y = new Float64Array(L), ws = new Float64Array(L);
  const re = new Float64Array(N_FFT), im = new Float64Array(N_FFT);
  for (let t = 0; t < T; t++) {
    for (let k = 0; k < N_BINS; k++) { const idx = k * T + t; re[k] = mag[idx] * cosP[idx]; im[k] = mag[idx] * sinP[idx]; }
    for (let k = 1; k < N_BINS - 1; k++) { re[N_FFT - k] = re[k]; im[N_FFT - k] = -im[k]; }
    ifft1024(re, im);
    const off = t * HOP;
    for (let n = 0; n < N_FFT; n++) { y[off + n] += re[n] * HANN[n]; ws[off + n] += HANN[n] * HANN[n]; }
  }
  const pad = N_FFT >> 1, fl = Math.max(L - 2 * pad, 0);
  const wav = new Float32Array(fl);
  let peak = 0;
  for (let i = 0; i < fl; i++) {
    const d = ws[i + pad], v = d > 1e-8 ? y[i + pad] / d : 0;
    wav[i] = v;
    if (Math.abs(v) > peak) peak = Math.abs(v);
  }
  const gain = peak > 0.92 ? 0.92 / peak : 1, tn = Math.tanh(0.95);
  for (let i = 0; i < fl; i++) wav[i] = Math.tanh(wav[i] * gain * 0.95) / tn;
  const fadeIn = Math.min(140, fl >> 2), fadeOut = Math.min(260, fl >> 2);
  for (let i = 0; i < fadeIn; i++) wav[i] *= i / fadeIn;
  for (let i = 0; i < fadeOut; i++) wav[fl - 1 - i] *= i / fadeOut;
  return wav;
}

// ---------- 24 kHz -> 48 kHz (windowed-sinc half-band interpolator, 2x) ----------
const HALF_TAPS = 24;
const INTERP = (() => {
  const taps = new Float64Array(2 * HALF_TAPS); // sample positions k + 0.5 for k = -HALF_TAPS .. HALF_TAPS-1
  let sum = 0;
  for (let i = 0; i < taps.length; i++) {
    const x = i - HALF_TAPS + 0.5;
    const sinc = Math.sin(Math.PI * x) / (Math.PI * x);
    const w = 0.5 * (1 + Math.cos(Math.PI * x / HALF_TAPS)); // Hann window over the kernel
    taps[i] = sinc * w; sum += taps[i];
  }
  for (let i = 0; i < taps.length; i++) taps[i] /= sum; // unity DC gain
  return taps;
})();

export function upsample2x(input) {
  const n = input.length, out = new Float32Array(n * 2);
  for (let i = 0; i < n; i++) {
    out[2 * i] = input[i];
    let acc = 0;
    for (let t = 0; t < 2 * HALF_TAPS; t++) {
      const idx = i + t - HALF_TAPS + 1; // taps positions are x = (t - HALF_TAPS) + 0.5 between idx-1 and idx
      if (idx >= 0 && idx < n) acc += INTERP[t] * input[idx];
    }
    out[2 * i + 1] = acc;
  }
  return out;
}

// ---------- seeded Gaussian noise (reproducible renders) ----------
function mulberry32(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6D2B79F5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}
function gaussian(length, scale, random) {
  const out = new Float32Array(length);
  for (let i = 0; i < length; i += 2) {
    const r = Math.sqrt(-2 * Math.log(Math.max(1e-7, random()))) * scale, theta = 2 * Math.PI * random();
    out[i] = r * Math.cos(theta);
    if (i + 1 < length) out[i + 1] = r * Math.sin(theta);
  }
  return out;
}

// ---------- engine ----------
const tick = () => new Promise((resolve) => setTimeout(resolve, 0));

export class EnpeEngine {
  /// `fetchBytes(name)` returns the model file as ArrayBuffer/Uint8Array; `config` is the parsed config.json.
  static async load(ort, config, fetchBytes, stage = () => {}) {
    if (!Array.isArray(config.vocab) || !config.voice_map || config.sample_rate !== SOURCE_RATE ||
        config.n_mels !== N_MELS || config.hop_length !== HOP || config.n_fft !== N_FFT ||
        config.mel_mean?.length !== N_MELS || config.mel_std?.length !== N_MELS)
      throw new Error("Enpe model configuration is not the expected Turbo6 layout");
    const options = { executionProviders: ["wasm"], graphOptimizationLevel: "all" };
    const sessions = {};
    for (const [key, file, label] of [["enc", "encoder.onnx", "textModel"], ["dec", "decoder_step.onnx", "decoderModel"], ["voc", "vocos_spec.onnx", "soundModel"]]) {
      stage(label, "running", file);
      sessions[key] = await ort.InferenceSession.create(new Uint8Array(await fetchBytes(file)), options);
      stage(label, "success", file);
    }
    const stoi = new Map(config.vocab.map((c, i) => [c, i]));
    return new EnpeEngine(ort, config, sessions, stoi);
  }

  constructor(ort, config, sessions, stoi) {
    this.ort = ort; this.config = config; this.sessions = sessions; this.stoi = stoi;
    this.mean = Float32Array.from(config.mel_mean); this.std = Float32Array.from(config.mel_std);
    this.steps = Number(config.recommended_steps) || 6;
    this.sway = config.sway_s !== undefined ? Number(config.sway_s) : -0.7;
  }

  /// Normalised sentences the model will actually read (also what the app logs as "normalized", never the raw text).
  prepare(text, pronunciations = []) {
    const prepared = autoPunctuateTr(spellOutTr(applyPronunciations(text, pronunciations)));
    return splitSentences(prepared, MAX_SENTENCE).map((sentence) => {
      let norm = normalizeTr(sentence);
      const letters = norm.replace(/[^a-zçğıöşüâîû ]/g, "").trim();
      if (letters.length > 0 && letters.length < 18 && !letters.includes(" ")) {
        norm = ", " + norm.replace(/^[,.\s]+/, "");
        if (!/[.!?]$/.test(norm)) norm += ".";
      }
      return norm;
    }).filter((norm) => /[a-zçğıöşüâîû]/.test(norm));
  }

  async synthSentence(norm, speakerId, speed, random) {
    const { ort } = this;
    const ids = [];
    for (const ch of norm) { const id = this.stoi.get(ch); if (id !== undefined) ids.push(id); }
    if (!ids.length) return new Float32Array(0);
    const enc = await this.sessions.enc.run({
      tokens: new ort.Tensor("int64", BigInt64Array.from(ids, BigInt), [1, ids.length]),
      spk_id: new ort.Tensor("int64", BigInt64Array.from([BigInt(speakerId)]), [1]),
    });
    const muX = enc.mu_x.data, logD = enc.log_dur.data;
    const spk = new Float32Array(enc.spk_dec.data), spkDims = enc.spk_dec.dims;
    const durations = new Int32Array(ids.length);
    let frames = 0;
    for (let i = 0; i < ids.length; i++) {
      durations[i] = Math.max(1, Math.round(Math.exp(logD[i]) / Math.max(speed, 0.5)));
      frames += durations[i];
    }
    if (frames > 4000) throw new Error("Enpe duration prediction is implausibly long");
    const muY = new Float32Array(N_MELS * frames);
    let position = 0;
    for (let i = 0; i < ids.length; i++) {
      for (let r = 0; r < durations[i]; r++, position++)
        for (let c = 0; c < N_MELS; c++) muY[c * frames + position] = muX[i * N_MELS + c];
    }
    const muTensor = new ort.Tensor("float32", muY, [1, N_MELS, frames]);
    const spkTensor = new ort.Tensor("float32", spk, spkDims);
    const steps = this.steps, ts = new Float32Array(steps + 1);
    for (let i = 0; i <= steps; i++) { const u = i / steps; ts[i] = u + this.sway * (Math.cos(0.5 * Math.PI * u) - 1 + u); }
    ts[0] = 0; ts[steps] = 1;
    const x = gaussian(N_MELS * frames, 0.667, random);
    for (let s = 0; s < steps; s++) {
      await tick();
      const out = await this.sessions.dec.run({
        x_t: new ort.Tensor("float32", x, [1, N_MELS, frames]), mu_y: muTensor,
        t: new ort.Tensor("float32", new Float32Array([ts[s]]), [1]), spk_dec: spkTensor,
      });
      const velocity = out.vel.data, dt = ts[s + 1] - ts[s]; // classifier-free guidance scale is 1.0 for Turbo6: one pass
      for (let i = 0; i < x.length; i++) x[i] += dt * velocity[i];
    }
    const mel = new Float32Array(N_MELS * frames);
    for (let c = 0; c < N_MELS; c++) {
      const m = this.mean[c], sd = this.std[c], row = c * frames;
      for (let t = 0; t < frames; t++) mel[row + t] = Math.max(-4.5, Math.min(4.5, x[row + t])) * sd + m;
    }
    const voc = await this.sessions.voc.run({ mel: new ort.Tensor("float32", mel, [1, N_MELS, frames]) });
    return istft(voc.mag.data, voc.cos_p.data, voc.sin_p.data, frames);
  }

  /// Speaks `sentences` (from `prepare`) with one of VOICES. Returns 48 kHz mono Float32 audio.
  async synthesize(sentences, voice, { speed = 1, seed = 42, onSentence = () => {} } = {}) {
    const speakerId = this.config.voice_map[voice];
    if (typeof speakerId !== "number") throw new Error(`Unknown Enpe voice: ${voice}`);
    const random = mulberry32(seed);
    const gap = Math.round(SOURCE_RATE * SENTENCE_GAP_SECONDS);
    const chunks = [];
    for (let i = 0; i < sentences.length; i++) {
      const audio = await this.synthSentence(sentences[i], speakerId, speed, random);
      if (audio.length) chunks.push(audio);
      onSentence(i + 1, sentences.length);
    }
    const total = chunks.reduce((a, c) => a + c.length, 0) + Math.max(0, chunks.length - 1) * gap;
    const merged = new Float32Array(total);
    let offset = 0;
    chunks.forEach((c, i) => { merged.set(c, offset); offset += c.length + (i < chunks.length - 1 ? gap : 0); });
    return upsample2x(merged);
  }
}

export function pcm16Wav(samples, rate = RATE) {
  const bytes = new Uint8Array(44 + samples.length * 2), view = new DataView(bytes.buffer);
  const tag = (offset, text) => { for (let i = 0; i < text.length; i++) view.setUint8(offset + i, text.charCodeAt(i)); };
  tag(0, "RIFF"); view.setUint32(4, 36 + samples.length * 2, true); tag(8, "WAVE"); tag(12, "fmt ");
  view.setUint32(16, 16, true); view.setUint16(20, 1, true); view.setUint16(22, 1, true);
  view.setUint32(24, rate, true); view.setUint32(28, rate * 2, true); view.setUint16(32, 2, true); view.setUint16(34, 16, true);
  tag(36, "data"); view.setUint32(40, samples.length * 2, true);
  for (let i = 0, o = 44; i < samples.length; i++, o += 2) {
    const c = Math.max(-1, Math.min(1, samples[i]));
    view.setInt16(o, c < 0 ? c * 0x8000 : c * 0x7FFF, true);
  }
  return bytes;
}
