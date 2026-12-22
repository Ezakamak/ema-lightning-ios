// SPDX-License-Identifier: Apache-2.0
// What the Enpe voices read for numbers, amounts, dates and abbreviations. EnpeText.swift must give the same (parity fixture).
import test from 'node:test';
import assert from 'node:assert/strict';
import { EnpeEngine, spellOutTr } from '../App/Resources/EMA/alt/enpe-engine.js';

const read = (text, rules = []) => EnpeEngine.prototype.prepare.call({}, text, rules);
const cases = {
  'Toplam 1.250,75 TL ödedim.': ['toplam bin iki yüz elli lira yetmiş beş kuruş ödedim.'],
  'Tam 1.000.000 kişi geldi.': ['tam bir milyon kişi geldi.'],
  'Dr. Ayşe geldi. Prof. Dr. Can gitti.': ['doktor ayşe geldi.', 'profesör doktor can gitti.'],
  'Elma, armut vb. aldık. Kalem vb. Sonra gittik.': ['elma, armut ve benzeri aldık.', 'kalem ve benzeri.', 'sonra gittik.'],
  'Kodum 1234567890123 oldu.': ['kodum bir iki üç dört beş altı yedi sekiz dokuz sıfır bir iki üç oldu.'],
  'Numaram 0532 123 45 00.': ['numaram sıfır beş yüz otuz iki yüz yirmi üç kırk beş sıfır sıfır.'],
  "12.05.2026'da saat 14.30'da 3. kata gel.": ["on iki mayıs iki bin yirmi altı'da saat on dört otuz'da üçüncü kata gel."],
  'Yıl 2020. Sonra taşındık.': ['yıl iki bin yirmi.', 'sonra taşındık.'],
  '5kg elma ve A4 kağıt al.': ['beş kilogram elma ve a dört kâğıt al.'],
  "Fiyatı 100 TL'ye indi, $25.99 değil.": ["fiyatı yüz lira'ya indi, yirmi beş dolar doksan dokuz sent değil."],
  '%12,5 arttı, 50% azaldı, -5 derece oldu.': ['yüzde on iki virgül beş arttı, yüzde elli azaldı, eksi beş derece oldu.'],
  'Sürüm 1.2.3 çıktı.': ['sürüm bir nokta iki nokta üç çıktı.'],
  'Gül Sok. No: 15 D: 4. Fişi prize sok. Sonra aç.': ['gül sokağı numara: on beş d: dört.', 'fişi prize sok.', 'sonra aç.'],
  'H. pylori ve M. Kemal, A.B.D. gibi.': ['h pylori ve m kemal, a b d gibi.'],
  'II. Selim, XX. yüzyıl, I. Dünya Savaşı, V. Hugo': ['ikinci selim, yirminci yüzyıl, birinci dünya savaşı, v hugo.'],
  'Günde 2x1 tablet, 5 mg/kg; 3 cm x 4 cm.': ['günde iki çarpı bir tablet, beş miligram bölü kilogram; üç santimetre çarpı dört santimetre.'],
  "250 ml su, 16 GB RAM, 5 kg'lık çuval, 45 m2 ev.": ["iki yüz elli mililitre su, on altı gigabayt ram, beş kilogram'lık çuval, kırk beş metrekare ev."],
  '80-90 km/sa hızla, 1,5 L, 25 °C.': ['saatte seksen-doksan kilometre hızla, bir virgül beş litre, yirmi beş santigrat derece.'],
  '5G ve 4K var, kaç kg. geldi': ['beş g ve dört k var, kaç kilogram geldi.'],
  'A Rh+ kan, 0 Rh(-) kan, Rh negatif.': ['a re he pozitif kan, sıfır re he negatif kan, re he negatif.'],
  '3 + 4 = 7, +90 212.': ['üç artı dört eşittir yedi, artı doksan iki yüz on iki.'],
  'destek@ornek.com adresine yaz. Site: https://www.ornek.com.tr/yeni-fiyat. İş bitti.': ['destek et işareti ornek nokta com adresine yaz.', 'site: www nokta ornek nokta com nokta tr bölü yeni tire fiyat.', 'iş bitti.'],
  'Önce 1453. Sok. No: 3, 3.lük, 2.sınıf, sn. Yılmaz, 5 sn. Bitti mi': ['önce bin dört yüz elli üçüncü sokak numara: üç, üçüncülük, ikinci sınıf, sayın yılmaz, beş saniye.', 'bitti mi?'],
  'Fiyat ₺50/m², 100 TL/kg.': ['fiyat elli lira bölü metrekare, yüz lira bölü kilogram.'],
  's. 45, Tel: 0216': ['sayfa kırk beş, telefon: sıfır iki yüz on altı.'],
  'Önce sınav. Sonra tatil var.': ['önce sınav.', 'sonra tatil var.'],
};
for (const [text, expected] of Object.entries(cases)) test(text, () => assert.deepEqual(read(text), expected));

test('no digit is ever dropped', () => {
  for (let n = 0; n < 3000; n++) for (const t of [`${n}`, `a${n}b`, `${n}.${n}`, `${n},${n}.${n}`, `0${n}-${n}:${n}/${n}%`]) {
    const out = read(`Değer ${t} oldu`).join(' ');
    assert.doesNotMatch(out, /[0-9]|undefined|NaN/, t);
    assert.ok(out.split(' ').length >= 3, `${t} -> ${out}`);
  }
});
test('long runs do not make reading slow', () => {
  for (const t of ['1'.repeat(50000), '5' + ' '.repeat(50000) + 'x', '2x'.repeat(20000), 'a@'.repeat(20000), '5 kg' + '/kg'.repeat(15000)]) {
    const start = performance.now();
    spellOutTr(t);
    assert.ok(performance.now() - start < 2000, t.slice(0, 8));
  }
});
test('a pronunciation rule still wins over the abbreviation rules', () => {
  assert.deepEqual(read('Dr. Can geldi.', [{ word: 'Can', pronunciation: 'Caan' }]), ['doktor caan geldi.']);
});
