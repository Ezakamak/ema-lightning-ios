#!/usr/bin/env python3
"""Regenerates the PDF import fixtures in IntegrationTests/Fixtures (reportlab; fonts: DejaVu Serif).

TXT and EPUB fixtures are *unmodified* Project Gutenberg downloads (public domain; see Fixtures/README.md) and are
not produced here. The PDFs are generated so that their layout traps are known exactly:

  swift-multicolumn-toc.pdf  (English) title page, contents page with dot leaders and page numbers, two-column body,
                             running header, "– N –" footer, outline entries for the three parts.
  rowmajor-two-column.pdf    (English) two columns whose text is drawn ROW BY ROW (left line 1, right line 1, left line 2, ...):
                             the content-stream order is the opposite of the reading order, as in some converters.
  turkce-sayfa-altbilgi.pdf  (Turkish; original text written for this repository) single column, "Sayfa N" footer,
                             running header, hyphenated line ends, outline, Turkish letters.

Usage: python3 scripts/make-import-fixtures.py <pg1080.txt> <output-dir>
"""
import sys, os
from reportlab.lib.pagesizes import A4
from reportlab.lib.styles import ParagraphStyle
from reportlab.lib.units import mm
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.platypus import (BaseDocTemplate, Frame, PageTemplate, Paragraph, Spacer, NextPageTemplate,
                                PageBreak, Flowable)

pdfmetrics.registerFont(TTFont("Serif", "/usr/share/fonts/truetype/dejavu/DejaVuSerif.ttf"))
pdfmetrics.registerFont(TTFont("Serif-Bold", "/usr/share/fonts/truetype/dejavu/DejaVuSerif-Bold.ttf"))
body = ParagraphStyle("body", fontName="Serif", fontSize=9.5, leading=13, spaceAfter=6, alignment=4)
h1 = ParagraphStyle("h1", fontName="Serif-Bold", fontSize=15, leading=19, spaceBefore=8, spaceAfter=10)
title = ParagraphStyle("title", fontName="Serif-Bold", fontSize=24, leading=30, alignment=1, spaceAfter=14)
sub = ParagraphStyle("sub", fontName="Serif", fontSize=11, leading=15, alignment=1)
toc_line = ParagraphStyle("toc", fontName="Serif", fontSize=11, leading=18)
W, H = A4
M = 20 * mm


class Bookmark(Flowable):
    """Zero-size flowable that registers an outline entry on the page where it lands."""
    def __init__(self, key, text):
        super().__init__(); self.key, self.text = key, text; self.width = self.height = 0
    def draw(self):
        self.canv.bookmarkPage(self.key)
        self.canv.addOutlineEntry(self.text, self.key, level=0)


class Doc(BaseDocTemplate):
    def __init__(self, *args, **kw):
        super().__init__(*args, **kw); self.pages = {}
    def afterFlowable(self, flowable):
        if isinstance(flowable, Bookmark): self.pages[flowable.key] = self.page


def decorate(header, footer_fmt, skip_first=True):
    def on_page(canvas, doc):
        canvas.saveState()
        canvas.setFont("Serif", 8)
        if doc.page > 1 or not skip_first: canvas.drawString(M, H - 12 * mm, header)
        canvas.setFont("Serif", 9)
        canvas.drawCentredString(W / 2, 12 * mm, footer_fmt.format(doc.page))
        canvas.restoreState()
    return on_page


def build(path, make_story, templates, **meta):
    doc = Doc(path, pagesize=A4, leftMargin=M, rightMargin=M, **meta)
    doc.addPageTemplates(templates)
    doc.build(make_story())
    return doc.pages


def english(src, out):
    text = open(src, encoding="utf8").read().replace("\r\n", "\n")
    start = text.index("It is a melancholy object")
    end = text.index("*** END OF THE PROJECT GUTENBERG EBOOK")
    paragraphs = [" ".join(p.split()) for p in text[start:end].split("\n\n") if p.strip()]
    third = len(paragraphs) // 3
    parts = [("I. The Problem", paragraphs[:third]), ("II. The Proposal", paragraphs[third:2 * third]),
             ("III. The Advantages", paragraphs[2 * third:])]
    on_page = decorate("A Modest Proposal — Jonathan Swift", "– {} –")
    gap = 8 * mm
    col_w = (W - 2 * M - gap) / 2
    single = PageTemplate("single", [Frame(M, 20 * mm, W - 2 * M, H - 40 * mm, id="full")], onPage=on_page)
    double = PageTemplate("double", [Frame(M, 20 * mm, col_w, H - 40 * mm, id="c1"),
                                     Frame(M + col_w + gap, 20 * mm, col_w, H - 40 * mm, id="c2")], onPage=on_page)

    def story(numbers):
        def make():
            s = [Spacer(1, 70 * mm), Paragraph("A Modest Proposal", title), Paragraph("Jonathan Swift · 1729", sub),
                 NextPageTemplate("single"), PageBreak(), Paragraph("Contents", h1)]
            for n, (name, _) in enumerate(parts):
                s.append(Paragraph(f"{name} {'.' * (48 - len(name))} {numbers[n]}", toc_line))
            s += [NextPageTemplate("double"), PageBreak()]
            for n, (name, paras) in enumerate(parts):
                s += [Bookmark(f"ch{n}", name), Paragraph(name, h1)] + [Paragraph(p, body) for p in paras]
                if n < len(parts) - 1: s.append(PageBreak())
            return s
        return make

    meta = dict(title="A Modest Proposal (import fixture)", author="Jonathan Swift")
    pages = build(os.devnull, story({0: 0, 1: 0, 2: 0}), [single, double], **meta)
    numbers = {n: pages[f"ch{n}"] for n in range(3)}
    build(out, story(numbers), [single, double], **meta)
    return numbers


TURKISH = [
    ("Birinci Bölüm: Liman", [
        "Sabahın ilk ışıkları limana vurduğunda balıkçı kayıkları çoktan denize açılmıştı. Rıhtımda yalnızca yaşlı Şükrü "
        "Kaptan kalmıştı; elinde ağların onarım iğnesi, gözleri ise ufuktaki sisteydi. “Bugün deniz bize cömert davranır,” "
        "dedi kendi kendine, çünkü ıslak ahşabın kokusu yağmurdan önceki sessizliğe benziyordu.",
        "Çocuklar okul yolunda rıhtımdan geçerken ona el sallardı. İçlerinden en küçüğü Ece, her sabah aynı soruyu sorardı: "
        "balıkların uykusu nasıl olurdu, geceleri hangi rüyaları görürlerdi? Kaptan gülümser, yanıt vermek yerine cebinden "
        "bir deniz kabuğu çıkarır ve kızın avucuna bırakırdı. Kulağına tutan herkes kendi cevabını duyardı.",
        "Öğleye doğru rüzgâr değişti. Kuzeyden gelen soğuk hava, çarşıdaki pazarcıların tezgâhlarını örtmesine yetecek kadar "
        "sertti. İstanbul’dan gelen yolcu vapuru iskeleye yanaştığında, kimse bu sıradan günün şehrin hafızasında bir "
        "yer edineceğini düşünmüyordu. Oysa en önemli hikâyeler çoğu zaman en sıradan sabahlarda başlar.",
        "Akşam olduğunda kayıklar teker teker döndü. Sepetler hamsi doluydu, ama asıl sevinç başka yerdeydi: kayıpları "
        "olduğu sanılan genç balıkçı Ömer, dört gün sonra sağ salim kıyıya çıkmıştı. Herkes onu çevreledi, soruların "
        "arkası kesilmedi; o ise yalnızca bir fincan sıcak çay istedi.",
        "Ömer çayını içerken yaşadıklarını anlatmaya başladı. Fırtına teknesini kayalıklara sürüklemiş, pusulası "
        "kırılmış, geceleri yıldızlara bakarak yönünü bulmaya çalışmıştı. Dinleyenler arasında en çok Şükrü Kaptan "
        "heyecanlandı, çünkü kendi gençliğinde yaşadığı bir geceyi hatırlamıştı."]),
    ("İkinci Bölüm: Fener", [
        "Fenerin bekçisi Hasan Efendi, yılların getirdiği yorgunluğa rağmen her akşam yüz kırk dört basamağı çıkardı. "
        "Basamakların her biri, ona göre, bir gemiyi güvenle limana ulaştırmanın bedeliydi. Lambayı yakarken "
        "uzun uzun düşünür, sonra defterine o günün hava durumunu, rüzgârın yönünü ve geçen gemilerin adlarını yazardı.",
        "Bir gece, sis yüzünden ışık denize ulaşamıyordu. Hasan Efendi, eski sirenin çalışması gerektiğini biliyordu fakat "
        "yıllardır kimse ona dokunmamıştı. Pasla kaplı kolu zorlukla çevirdi; derin, hüzünlü bir ses karanlığı yardı. "
        "Uzakta bir geminin düdüğü karşılık verdi ve bekçi ilk kez o gece rahatça nefes aldı.",
        "Sabah olduğunda liman halkı fenerin önünde toplanmıştı. Kimi çay getirmiş, kimi simit; çocuklar bekçiye "
        "çizdikleri resimleri uzatıyordu. Hasan Efendi bu ilgiden utandı, fakat Ece’nin çizdiği resmi, yani fenerin "
        "tepesinde parlayan sarı yıldızı, defterinin ilk sayfasına yapıştırdı.",
        "Kış boyunca fener her gece yandı. Bahar geldiğinde Hasan Efendi emekli olmak istediğini söyledi, ama "
        "belediyeden gelen genç memur ona yeni bir lamba ve daha geniş bir defter armağan edince fikrinden vazgeçti. "
        "Basamaklar hâlâ yüz kırk dörttü; yalnızca artık çıkarken yalnız değildi.",
        "Son sayfaya şunu yazdı: “Işığı yakmak bir iş değil, bir söz vermektir. Denizdekiler bunu bilmez, "
        "ama bilmeleri de gerekmez.” Sonra lambayı söndürdü, anahtarı Ece’ye uzattı ve ilk kez merdiveni "
        "inerken sayıları saymadı."]),
]
VOWELS = set("aeıioöuüAEIİOÖUÜâîû")


def hyphenate(word, room, font, size):
    """Naive Turkish-style break after a vowel (before a consonant); returns (head+'-', tail) or None."""
    for k in range(len(word) - 3, 2, -1):
        if word[k - 1] in VOWELS and word[k] not in VOWELS and word[k].isalpha():
            head = word[:k] + "-"
            if pdfmetrics.stringWidth(head, font, size) <= room: return head, word[k:]
    return None


def wrap(text, font, size, width):
    lines, line = [], ""
    for word in text.split():
        trial = (line + " " + word).strip()
        if pdfmetrics.stringWidth(trial, font, size) <= width: line = trial; continue
        room = width - pdfmetrics.stringWidth(line + " ", font, size)
        split = hyphenate(word, room, font, size) if line and word.isalpha() else None
        if split: lines.append(line + " " + split[0]); line = split[1]
        else: lines.append(line); line = word
    if line: lines.append(line)
    return lines


def turkish(out):
    from reportlab.pdfgen import canvas
    c = canvas.Canvas(out, pagesize=A4)
    c.setTitle("Liman Hikâyeleri (içe aktarma örneği)"); c.setAuthor("EMA Lightning test verisi")
    size, leading, width = 13, 24, W - 2 * M - 30 * mm
    page = 0
    pages = {}

    def start_page():
        nonlocal page
        page += 1
        c.setFont("Serif", 8); c.drawString(M, H - 12 * mm, "Liman Hikâyeleri — Örnek Metin")
        c.setFont("Serif", 9); c.drawCentredString(W / 2, 12 * mm, f"Sayfa {page}")
        return H - 30 * mm
    y = start_page()
    for n, (name, paras) in enumerate(TURKISH):
        if n > 0:
            c.showPage(); y = start_page()
        key = f"b{n}"; c.bookmarkPage(key); c.addOutlineEntry(name, key, level=0); pages[key] = page
        c.setFont("Serif-Bold", 16); c.drawString(M, y, name); y -= 34
        for p in paras:
            for line in wrap(p, "Serif", size, width):
                if y < 95 * mm:
                    c.showPage(); y = start_page()
                c.setFont("Serif", size); c.drawString(M, y, line); y -= leading
            y -= 10
    c.save()
    return {"pages": page, **pages}


def rowmajor(src, out):
    from reportlab.pdfgen import canvas
    text = open(src, encoding="utf8").read().replace("\r\n", "\n")
    start = text.index("It is a melancholy object")
    paragraphs = [" ".join(p.split()) for p in text[start:text.index("*** END OF THE PROJECT GUTENBERG EBOOK")].split("\n\n") if p.strip()][:12]
    gap = 10 * mm
    col_w = (W - 2 * M - gap) / 2
    size, leading = 10, 14
    lines = []
    for p in paragraphs:
        lines += wrap(p, "Serif", size, col_w) + [""]
    c = canvas.Canvas(out, pagesize=A4)
    c.setTitle("Row-major two columns (import fixture)")
    per_column = int((H - 45 * mm) // leading)
    per_page = 2 * per_column
    for page_start in range(0, len(lines), per_page):
        chunk = lines[page_start:page_start + per_page]
        left, right = chunk[:per_column], chunk[per_column:]
        for row in range(per_column):  # row-major: the stream alternates between the columns
            y = H - 25 * mm - row * leading
            for column, content in ((0, left), (1, right)):
                if row < len(content) and content[row]:
                    c.setFont("Serif", size)
                    c.drawString(M + column * (col_w + gap), y, content[row])
        c.showPage()
    c.save()


if __name__ == "__main__":
    src, directory = sys.argv[1], sys.argv[2]
    os.makedirs(directory, exist_ok=True)
    print("contents page numbers", english(src, os.path.join(directory, "swift-multicolumn-toc.pdf")))
    rowmajor(src, os.path.join(directory, "rowmajor-two-column.pdf"))
    print("turkish outline pages", turkish(os.path.join(directory, "turkce-sayfa-altbilgi.pdf")))
