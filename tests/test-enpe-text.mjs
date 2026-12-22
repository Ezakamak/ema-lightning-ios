// SPDX-License-Identifier: Apache-2.0
// What the Enpe voices read for numbers, amounts, dates and abbreviations. EnpeText.swift must give the same (parity fixture).
import test from 'node:test';
import assert from 'node:assert/strict';
import { EnpeEngine } from '../App/Resources/EMA/alt/enpe-engine.js';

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
  '5kg elma ve A4 kağıt al.': ['beş kg elma ve a dört kâğıt al.'],
  "Fiyatı 100 TL'ye indi, $25.99 değil.": ["fiyatı yüz lira'ya indi, yirmi beş dolar doksan dokuz sent değil."],
  '%12,5 arttı, 50% azaldı, -5 derece oldu.': ['yüzde on iki virgül beş arttı, yüzde elli azaldı, eksi beş derece oldu.'],
  'Sürüm 1.2.3 çıktı.': ['sürüm bir nokta iki nokta üç çıktı.'],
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
test('a pronunciation rule still wins over the abbreviation rules', () => {
  assert.deepEqual(read('Dr. Can geldi.', [{ word: 'Can', pronunciation: 'Caan' }]), ['doktor caan geldi.']);
});
