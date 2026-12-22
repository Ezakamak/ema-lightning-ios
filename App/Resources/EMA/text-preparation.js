// SPDX-License-Identifier: Apache-2.0
// Prose formatting and literal pronunciation hints only. Original input is never edited.
const WORD = String.raw`[\p{L}\p{N}_]`;
const escape = (value) => value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
const turkishLetters = /[çğıöşüÇĞÖŞÜ]/u;

function literalPattern(word) {
  const turkish = turkishLetters.test(word);
  return [...word].map((char) => {
    if (/\s/u.test(char)) return '[ \\t]+';
    if (!turkish && /[iIİ]/u.test(char)) return '[iIİ]';
    const low = char.toLocaleLowerCase('tr'), high = char.toLocaleUpperCase('tr');
    return low === high ? escape(char) : `(?:${escape(low)}|${escape(high)})`;
  }).join('');
}

// Two character tries preserve Turkish i/ı and ASCII-brand dotted-İ semantics.
const compiled = new WeakMap();
const boundary = ch => ch !== undefined && /[\p{L}\p{N}_]/u.test(ch);
const fold = (ch, tr) => /[ \t]/u.test(ch) ? ' ' :
  (!tr && /[iIİ]/u.test(ch) ? 'i' : ch.toLocaleLowerCase('tr'));
// Turkish inflection written without an apostrophe (maillerime, podcastleri, PDFler). Mirrored exactly by
// EMANativeCore BareSuffix. Only a complete chain of nominal endings that keeps vowel harmony is accepted, so
// "AppleStore", "pineapple" or "officer" never match. Verb building (googlelamak) and -lık are out of scope.
const ENDING = '(?:[yn]?[ıiuüae]|n?[dt][ae]n?|n?[ıiuü]n|y?l[ae]|n?c[ae])';
const BARE_SUFFIX = new RegExp('^(?:l[ıiuü]|s[ıiuü]z|[cç][ıiuü])?(?:l[ae]r)?(?:s?[ıiuü]|[ıiuü]?[mn](?:[ıiuü]z)?)?' +
  ENDING + '?(?:ki(?:ler)?(?:n?[ıiae]|n?den?|n?in|yle|le)?)?(?:y?[dt][ıiuü](?:m|n|k|l[ae]r)?|y?m[ıiuü]ş|y?s[ae][mnk]?|[dt][ıiuü]r)?$', 'u');
// These stems plus an ending are other real words (geminin = "of the ship", wave); they need an apostrophe.
const APOSTROPHE_ONLY = new Set(['gemini', 'wav']);
const FRONT = /[eiöü]/u, BACK = /[aıou]/u, VOWEL = /[aeıioöuü]/gu;
const isUpper = s => s !== s.toLocaleLowerCase('tr') && s === s.toLocaleUpperCase('tr');
function bareSuffixEnd(chars, start, end, rule) {
  let stop = end;
  while (stop < chars.length && stop - end <= 16 && /\p{L}/u.test(chars[stop])) stop++;
  if (stop === end || stop - end > 16 || boundary(chars[stop]) || !/[\p{L}\p{N}]/u.test(chars[end - 1])) return 0;
  const stem = chars.slice(start, end).join(''), typed = chars.slice(end, stop).join('');
  const suffix = typed.toLocaleLowerCase('tr'), length = [...rule.key].length, loud = isUpper(stem);
  if (APOSTROPHE_ONLY.has(rule.key)) return 0;
  // Short stems collide with Turkish words (ai + le): two letters must be typed as capitals, three letters
  // as capitals unless the rule itself is an acronym (pdfler).
  if (length <= 2 && !loud || length === 3 && !loud && !isUpper(rule.word)) return 0;
  if (typed !== suffix && !(loud && length > 3 && isUpper(typed))) return 0;
  if (!BARE_SUFFIX.test(suffix)) return 0;
  const vowels = suffix.replace(/ki.*$/u, '').match(VOWEL) ?? [];
  if (vowels.some(v => FRONT.test(v)) && vowels.some(v => BACK.test(v))) return 0;
  if (vowels.length) {
    const last = [rule.key, rule.reading.toLocaleLowerCase('tr')].map(s => (s.match(VOWEL) ?? []).pop()).filter(Boolean);
    if (!last.some(v => FRONT.test(v) === FRONT.test(vowels[0]))) return 0;
  }
  return stop;
}
export function compilePronunciations(rules) {
  if (!Array.isArray(rules) || rules.length > 100300) throw Error('Telaffuz sözlüğü sınırı aşıldı.');
  const roots = [new Map(), new Map()];
  rules.forEach((r, order) => {
    if (!r || typeof r.word !== 'string' || typeof r.pronunciation !== 'string' ||
        !r.word.trim() || r.word.length > 128 || !r.pronunciation.trim() || r.pronunciation.length > 256)
      throw Error('Geçersiz telaffuz kuralı.');
    const word = r.word.normalize('NFC'), tr = turkishLetters.test(word);
    let node = roots[Number(tr)], key = '';
    for (const ch of word) {
      const c = fold(ch, tr);
      key += c;
      if (!node.has(c)) node.set(c, new Map());
      node = node.get(c);
    }
    const old = node.get(null);
    if (!old) node.set(null, {word, key, reading:r.pronunciation, length:r.word.length, order});
  });
  return text => {
    const chars = [...text]; let output = '';
    for (let i=0; i<chars.length;) {
      let best;
      if (!boundary(chars[i-1])) for (let mode=0; mode<2; mode++) {
        let node=roots[mode];
        for (let j=i; j<chars.length; j++) {
          const c=fold(chars[j], Boolean(mode));
          node=node.get(c); if (!node) break;
          // A literal space in a rule accepts one or more horizontal spaces.
          if (c===' ') while (/[ \t]/u.test(chars[j+1] ?? '') && !node.has(' ')) j++;
          const hit=node.get(null);
          if(!hit || (best && (hit.length<best.length || (hit.length===best.length && hit.order>=best.order)))) continue;
          const stop=boundary(chars[j+1]) ? bareSuffixEnd(chars,i,j+1,hit) : j+1;
          if(stop) best={...hit,end:j+1,stop};
        }
      }
      if (!best) { output+=chars[i++]; continue; }
      let end=best.stop, suffix=chars.slice(best.end,end).join('').toLocaleLowerCase('tr');
      if (!suffix && /[’']/u.test(chars[end] ?? '')) {
        let j=end+1; while(j<chars.length && /\p{L}/u.test(chars[j])) j++;
        if(j>end+1 && j-end-1<=12 && !boundary(chars[j])) {suffix=chars.slice(end+1,j).join('');end=j;}
      }
      output+=best.reading+suffix; i=end;
    }
    return output;
  };
}
export function applyPronunciations(text, rules = []) {
  let matcher=compiled.get(rules);
  if(!matcher) { matcher=compilePronunciations(rules); compiled.set(rules,matcher); }
  return matcher(text);
}

// All-capital Turkish words (ANKARA, MERHABA) are read as words; real acronyms (TBMM, ABD) keep
// letter-by-letter reading by the normalizer. Mirrored exactly by EMANativeCore UppercaseReading.
const VOWELS = new Set('aeıioöuüâîû');
const ONSETS = new Set(['bl','br','dr','fl','fr','gl','gr','kl','kr','pl','pr','sk','sl','sm','sn','sp','st','tr','şp','şt']);
const CODAS = new Set(['ft','hç','ks','lç','lf','lk','lm','lp','ls','lt','nç','nd','nf','ng','nk','ns','nt','ps','rç','rd','rf','rg','rk','rm','rp','rs','rş','rt','sk','st','şk','şt','ym','yn','yt']);
const SPELLED = new Set(['AB','ABD','AI','AK','API','BM','CEO','CFO','CTO','CPU','GPU','İTÜ','İÜ','OK','UI','UX','TV']);
const WORDLIKE = new Set(['YÖK','MİT','TOKİ','ODTÜ']);
const ROMAN = /^[IVXLCDM]+$/u;
const TURKISH_LATIN = /^[A-ZÇĞİÖŞÜÂÎÛ]+$/u;
function pronounceable(word) {
  const chars = [...word];
  const isVowel = chars.map(c => VOWELS.has(c));
  if (!isVowel.includes(true)) return false;
  const first = isVowel.indexOf(true), last = isVowel.lastIndexOf(true);
  if (first > 2 || (first === 2 && !ONSETS.has(chars[0] + chars[1]))) return false;
  const tail = chars.length - 1 - last;
  if (tail > 2 || (tail === 2 && !CODAS.has(chars[last + 1] + chars[last + 2]))) return false;
  let run = 0;
  for (let i = first; i <= last; i++) { run = isVowel[i] ? 0 : run + 1; if (run > 3) return false; }
  return true;
}
export function readUppercaseWords(text) {
  const token = /(?<![\p{L}\p{N}_])\p{Lu}{2,}(?![\p{L}\p{N}_])/gu;
  const all = text.match(/(?<![\p{L}\p{N}_])\p{L}{2,}(?![\p{L}\p{N}_])/gu) ?? [];
  const caps = all.filter(w => w === w.toLocaleUpperCase('tr') && w !== w.toLocaleLowerCase('tr'));
  const shouted = caps.length >= 2 && caps.length * 2 >= all.length;
  return text.replace(token, (word, offset) => {
    // A capitalised suffix after an apostrophe (ANKARA'DA) is an ordinary lowercase suffix.
    if (offset >= 2 && /['’]/u.test(text[offset - 1]) && /\p{L}/u.test(text[offset - 2])) return word.toLocaleLowerCase('tr');
    if (!TURKISH_LATIN.test(word) || ROMAN.test(word) || SPELLED.has(word)) return word;
    const lower = word.toLocaleLowerCase('tr');
    const asWord = WORDLIKE.has(word) || (pronounceable(lower) && ([...word].length >= 4 || shouted));
    return asWord ? word[0] + lower.slice(1) : word;
  });
}

export function prepareForSpeech(input, rules = []) {
  let text = input.normalize('NFC')
    .replace(/[\x00-\x08\x0b-\x1f\x7f-\x9f\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069\ue000-\uf8ff]/gu, ' ')
    .replace(/\u200b/gu, ' ').replace(/[\u2060\ufeff]/gu, '')
    .replace(/[’‘ʼ´`]/gu, ch => ch === '`' ? '`' : "'")
    .replace(/&nbsp;/gi, ' ').replace(/&amp;/gi, '&').replace(/&quot;/gi, '"').replace(/&apos;/gi, "'");

  // Markdown has no spoken syntax: retain captions, inline code and paragraph text.
  text = text.replace(/^[ \t]*(?:`{3,}|~{3,})[\w+-]*[ \t]*$/gm, '')
    .replace(/!?\[([^\]\n]+)\]\((?:https?:\/\/|www\.|mailto:)[^\s)]*(?:[ \t]+"[^"\n]*")?\)/giu, '$1')
    .replace(/`([^`\n]+)`/gu, '$1')
    .replace(/(?<![\p{L}\p{N}_])\*\*([^\n]+?)\*\*(?![\p{L}\p{N}_])/gu, '$1').replace(/(?<![\p{L}\p{N}_])__([^\n]+?)__(?![\p{L}\p{N}_])/gu, '$1').replace(/~~([^\n]+?)~~/gu, '$1')
    .replace(/(?<![\p{L}\p{N}_*])([*_])([^\n*_]+?)\1(?![\p{L}\p{N}_*])/gu, '$2')
    .replace(/^[ \t]{0,3}#{1,6}[ \t]+/gm, '').replace(/^[ \t]*>+[ \t]?/gm, '')
    .replace(/^[ \t]*(?:-{3,}|_{3,}|\*{3,}|={3,})[ \t]*$/gm, '')
    .replace(/^[ \t]*\|?[ \t]*:?-{3,}:?[ \t]*(?:\|[ \t]*:?-{3,}:?[ \t]*)+\|?[ \t]*$/gm, '');

  // Shield electronic addresses and numeric expressions before punctuation/dictionary changes.
  const protectedText = [];
  const protect = (value) => { protectedText.push(value); return String.fromCharCode(0xe000 + protectedText.length - 1); };
  text = text.replace(/\b(?:https?:\/\/|www\.)[^\s<>"“”]+/giu, match => {
    let body = match, tail = '';
    while (/[.,;!?]$/u.test(body)) { tail = body.slice(-1) + tail; body = body.slice(0, -1); }
    for (const [open, close] of [['(', ')'], ['[', ']'], ['{', '}']]) {
      while (body.endsWith(close) && [...body].filter(c => c === close).length > [...body].filter(c => c === open).length) {
        tail = close + tail; body = body.slice(0, -1);
      }
    }
    return protect(body) + tail;
  });
  text = text.replace(/[\p{L}\p{N}._%+-]+@[\p{L}\p{N}-]+(?:\.[\p{L}\p{N}-]+)+/gu, protect)
    .replace(/\b(?:[\p{L}\p{N}](?:[\p{L}\p{N}-]{0,62})\.)+(?:com|net|org|edu|gov|io|ai|app|dev|co|tr|uk|de|fr|me)\b(?:\/[^\s<>"“”]*)?/giu, protect);

  text = text.replace(/(?<![\p{L}\p{N}])(?:\+\d{1,3}[ \t-]*)?\(?\d{3,4}\)?[ \t-]+\d{3}[ \t-]+\d{2}[ \t-]+\d{2}(?!\d)/gu, protect);

  // Numbered list punctuation is layout, not a bracket or an ordinal instruction.
  text = text.replace(/^[ \t]*(?:(\d{1,3})[.)]|\((\d{1,3})\))[ \t]+(?=\S)/gm, (_, a, b) => `${a ?? b}, `)
    .replace(/^[ \t]*[-*+•◦▪▸►●][ \t]+(?:\[[ xX✓✔]\][ \t]*)?/gm, '')
    .replace(/^[ \t]*[☐☑✓✔][ \t]+/gm, '')
    .replace(/^[ \t]*\[[ xX✓✔]\][ \t]+/gm, '')
    .replace(/^[ \t]*([a-zA-ZçğıöşüÇĞİÖŞÜ])\)[ \t]+/gm, '$1, ');

  text = text.replace(/\([^()\n]+\)/gu, match => /^\([\d\s.,+\-−*\/×÷%=^]+\)$/u.test(match) && /[+\-−*\/×÷=^]/u.test(match) ? protect(match) : match)
    .replace(/(?<![\p{L}\p{N}_])(?:\d+(?:[.,]\d+)?|[a-zA-Z])(?:[ \t]*[+*\/=^×÷−-][ \t]*(?:\d+(?:[.,]\d+)?|[a-zA-Z]))+(?![\p{L}\p{N}_])/gu, match => /\d/u.test(match) ? protect(match) : match);

  text = readUppercaseWords(applyPronunciations(text, rules));
  text = text.replace(/["“„«]([^"\n”»]+)["”»]/gu, ' $1 ')
    .replace(/(^|[^\p{L}\p{N}])'([^'\n]+)'(?=$|[^\p{L}\p{N}])/gu, '$1$2')
    .replace(/(?<!\d)["“”„«»]/gu, ' ')
    .replace(/[\(\[\{]/gu, ', ').replace(/[\)\]\}]/gu, ', ')
    .replace(/(^|[^\p{L}\p{N}])[@#](?=[\p{L}_])/gu, '$1')
    .replace(/[ \t]*\|[ \t]*/gu, ', ').replace(/&/gu, ' ve ')
    .replace(/[•◦▪▸►●★☆]/gu, ', ').replace(/`/gu, ' ')
    .replace(/(?<=[\p{L}])\*(?![\p{L}\p{N}*])|(?<![\p{L}\p{N}*])\*(?=[\p{L}])/gu, '')
    .replace(/(?<!\d):|:(?!\d)|;/gu, ', ')
    .replace(/\p{Extended_Pictographic}(?:\uFE0F|\p{Emoji_Modifier}|\u200D\p{Extended_Pictographic})*/gu, ' ')
    .replace(/\p{Regional_Indicator}{2}/gu, ' ').replace(/[\uFE0F\u20E3\u200D]/gu, '')
    .replace(/…|\.{2,}/gu, '. ').replace(/[!?]{2,}/gu, value => value.includes('?') ? '?' : '!')
    .replace(/\s*\n+\s*/gu, ', ').replace(/(?:,\s*){2,}/gu, ', ')
    .replace(/([.!?])\s*,\s*/gu, '$1 ').replace(/,\s*([.!?])/gu, '$1')
    .replace(/[ \t]+([,.!?])/gu, '$1')
    .replace(/^[\s,]+|[\s,]+$/gu, '').replace(/[ \t]+/gu, ' ');
  text = text.replace(/[\ue000-\uf8ff]/gu, ch => protectedText[ch.charCodeAt(0) - 0xe000] ?? ' ');
  if (text.length > 8000) throw new Error('Telaffuz kuralları metni çok uzattı. Uzun okunuşları kısaltın.');
  return text;
}
