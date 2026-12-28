# Design review of 1.4.1, 2026-12-27

The final list of the lead reviewer, who merged four independent reviews (visual, usability, accessibility, Turkish copy) of simulator screenshots. Line numbers and "in the tree" refer to the working copy of that afternoon. Most points have been written since (see `HANDOFF.md`); none has been checked on new screenshots. Paths under `/tmp` no longer exist.

Not yet, but the concept is no longer the question: the reading page, the one strip and the library have a character of their own and can stand beside the best reading apps. What keeps it from that level is trust. The page stays grey after every reading, the shared video cuts words in half, a written text can still get lost, the strip cannot stop everything that sounds, and nobody has looked at it on an iPad. Most of the critics' points are already in the working tree and right (seen 16:33); this list holds what is open, where I decide against the tree, and what all four missed. I checked pictures and code and rendered mocks, but ran no build; the points about iPad, 320 pt width and large “1,25×” are calculated from the code.

## 1. [must] pm/51-koyu-okunuyor.png (strip: “Bitti, kitaplığa kaydedildi”, “Oku”; page: only the last sentence is white, the rest #AEAEB5, no margin line). App/Features/Reader/PageTextView.swift:100, Coordinator.show()

**Problem.** Missed by all four. After every text of your own that was heard to its end the page stays grey, as if switched off. By the same code “Düzenle” touched while it reads leaves you writing in a grey text. Cause: when reading ends, `reading` is nil, so `old?.passages == reading?.passages` is false, `dimmed` becomes false and nothing is coloured back.

**Fix.** `let dimmed = old?.isPlaying == true && old?.current != nil && (reading == nil || old?.passages == reading?.passages)`. Two tests: read a short text to its end; touch “Düzenle” while it reads. Both times every letter must have the label colour. Take picture 51 again.

## 2. [must] pm/17-geri-al.png. App/Features/Speech/SpeechViewModel.swift:280 (textIsUnread) and 328 (shelf.remove); App/Features/Root/RootView.swift paste(), replaceDraft(); App/Features/Library/LibraryPage.swift (no section yet). Mock: /tmp/claude-0/s/552129213223/scratchpad/agents/lead/strip.png, frames 2 and 6 (in 2 the right slot is of course “Dosya”)

**Problem.** The shelf for unread texts is in the tree, but its rule is wrong. A text counts as read as soon as reading was started, and its draft leaves the shelf at that moment. A text read with Apple's voice (never saved), one stopped half way and one whose recording was deleted are then gone, while the strip says “Önceki metin kitaplıkta”. The drafts are not visible anywhere yet. After a paste that is read at once the message lives about a second, because `.playing` drops it.

**Fix.** 1. Unread means: no recording holds this text. Delete `clean != spokenText`; take a draft off the shelf only when its recording has been saved.
2. Library, above “Kitaplar”: section “Taslaklar”. First the text on the page if no recording holds it, then the shelf, newest first. Row: first words in New York body regular, below “Okunmadı · Bugün 09:41” in grey footnote, no sign; “•••” and swipe hold “Sil…”. A touch pauses what sounds, shelves the text that is on the page and puts this one there (showingTrack: false). Search looks into drafts too.
3. Messages “Taslak kitaplıkta” / “Önceki metin kitaplıkta” with “Geri al” and ×, 30 s, with VoiceOver and Switch Control 60 s (old: “Metin temizlendi”, “Metin değiştirildi”). A paste that is read at once says nothing.

## 3. [must] The shared MP4 and pm/14-paylas.png, last row. App/Infrastructure/Export/CaptionVideoExporter.swift:18, 97-131; ExportCoordinator.swift:18. Drawn from the code next to the proposal: /tmp/claude-0/s/552129213223/scratchpad/agents/lead/video.png

**Problem.** The copy critic saw the false words; the picture is worse. `.byCharWrapping` cuts words at the end of a line (“kalkı/p”, “açtığımd/a”). The video still wears the old look: red gradient, logo tile, capitals, bold SF, system red. It is the one part of this app that other people see. “Türkçe, senin sesinle.” is untrue (the voice is artificial), “EMA ile oluşturuldu” is untrue for Enpe, Antalia and Yazgı, and anything over 3 minutes fails with “Video için ses süresi geçersiz.”

**Fix.** White ground, no gradient, no logo tile, no time counter. Sentence in New York semibold 56 px, black, x 72, width 576, `.byWordWrapping`; beside it the crimson line #B3122A, 6 px, at x 36. Bar 576 × 6 at y 1080, #B3122A on #E4E4E6. Below it “EMA Lightning” (SF semibold 24, black) and the voice (SF 22, #5A5A62).
Texts: 113 “Türkçe, senin sesinle.” and 126 “METİNDEN SESE” → out. 131 “EMA ile oluşturuldu” → “Yapay zekâ sesiyle okundu: Enpe AI, Kadın 1” (recording.voiceName with a comma). 18 → “Video en çok 3 dakika olabilir. Bu kaydı MP3 olarak paylaş.” ExportCoordinator 18 “Dikey video; metin sesle birlikte yaklaşık olarak ilerler” → “Altyazılı dikey video, en çok 3 dakika”; the row is switched off for recordings over 180 s.

## 4. [must] App/Features/Dock/Dock.swift:137-145 (MainAction.mode) and 295-298 (name); RootView.magicTap()

**Problem.** The strip follows the page, not the sound. With a draft on the page and something else playing (headphone button after “Yeni”, “Geri al” while a book plays, soon a touch on a draft) it offers “Oku”, and nothing on the screen stops the voice. This completes usability 8 and access 2; Magic Tap itself is right in the tree.

**Fix.** First rule after Apple's voice: `if player.phase == .playing || player.phase == .waiting { return .transport }`, on every page. The line then names what is heard, with ⌃ and a touch that leads there, whenever the page shows something else: decide by “the page shows this track”, not by `isOnPage`. While the keyboard is open show only the row of controls. The rest stays: heard to its end and not on its page = small strip; Magic Tap = main button; a voice sample stops first.
Tests: a book plays, open a draft, the main button pauses. Paused recording, new text, Magic Tap reads the new text.

## 5. [must] Dock.swift:68 and 89-93; DockArea.swift “copyNotice”; Palette.pasteTile. No picture of either paste button exists

**Problem.** In the tree “Yapıştır” disappears while the keyboard is open. “Yeni” opens the keyboard, so the most frequent way of all, “Yeni” then “Yapıştır”, now ends at a grey “Oku” that cannot be pressed. The button has the system's size, not the 164 × 60 pt of “Yaz” and “Oku”. The second one in the message row is dark grey, a colour nothing else here has.

**Fix.** Empty page: text on the clipboard → “Yapıştır”, with or without keyboard; nothing there and keyboard open → “Oku” switched off; otherwise “Yaz”.
Build both with UIPasteControl in a fixed frame. In the middle 164 × 60 pt, capsule, sign and word, base colour BrandFill, white. In the message row 44 pt high, word only, base colour Tile, letters in label colour; then the strip has one red button and pasteTile can go.
The row “Yeni bir metin kopyaladın” stays, once per copy: it leaves as soon as something is read or written and never returns for the same copy. A paste by long press into the empty page follows “Yapıştırınca hemen oku”.

## 6. [must] Dock.swift:365-378 (DockRow), 383-399 (SlotLabel), 450 (speed). All pictures at the largest size show “1×” (se/63, se/70). Calculated from measured widths

**Problem.** Missed by all four. At the accessibility sizes “1,25×” is 88 pt wide and `fixedSize()`. On the iPhone SE it lies on the sign of “Sonraki” (227 to 315 pt against 227 to 260); 0,75, 1,5, 1,75 and 2,5 do the same or touch it. At 320 pt width (Display Zoom, which people with low vision use, or a narrow iPad window) the row needs 310 pt and has 272: the slots overlap by 19 pt on each side, at large text by 34.

**Fix.** Speed value: no fixedSize, minimumScaleFactor(0.5), at most 48 pt wide. When the row has less than 300 pt: outer slots 50, inner slots 44, disc at most 72 pt (268 together). Check with 1,25× at the largest size on the SE, and at 320 pt width.

## 7. [must] pm/69-xxxl-kitap-acma.png (“10 sn” readable below “Dinle”; crop: /tmp/claude-0/s/552129213223/scratchpad/agents/lead/mainaction.png), pm/20, pm/30, pm/68, se/66. App/DesignSystem/PlatformStyle.swift mainAction(); PageView.swift “ways”; RootView.PageFade

**Problem.** The page fade in the tree settles the worst visual point. `safeAreaBar`, which the visual critic wanted to try first, would not: in 69 the system's edge only lightens the text. Apple's notes for iOS 27.3 (188312290) also say that apps built with the iOS 26 SDK get a fully transparent edge above a safeAreaBar on iOS 27 before 27.3. The sheets with “Dinle” and “Kabul et ve indir” still use it. And the pill “Okunan yere dön” now stands in the fade, its lower 16 pt washed out.

**Fix.** mainAction on every system: `safeAreaInset(edge: .bottom, spacing: 0)` on the same ground as the strip, a 24 pt gradient and then systemBackground down to the edge. Pills “Okunan yere dön” and “Önceki yere dön”: `.padding(.bottom, dockInset + 28)`.
Test in 20, 30, 32, 40, 64, 66, 68, 69, 70: no letter inside, beside or below the strip or the button.

## 8. [must] pm/16-hata.png, se/16-hata.png. Dock.swift MainAction.Role and 305, 316, 331; DockArea.swift `.problem`; SpeechViewModel.swift:77, 448, 750. Mock: /tmp/claude-0/s/552129213223/scratchpad/agents/lead/strip.png, frame 1

**Problem.** The notice repeats the strip: a grey “Yeniden dene” above a crimson “Oku” that does the same, 243 pt high together. When a text or a book broke off in the middle, the disc shows “play” although it has to try again.

**Fix.** New role `.retry` while the problem can be tried again (also when storage is full): capsule with arrow.clockwise and “Yeniden dene”; in the middle of a text the disc with the same sign and the label “Yeniden dene”. It calls retry().
The row keeps the words, the other way out and ×, on one line, 132 pt in all: “Ses hazırlanamadı.” [Ses seç]; “Kitabın devamı hazırlanamadı.” [EMA ile oku]; 77 “Boş yer bitti. Birkaç kaydı silersen okumaya devam ederim.” → “Boş yer bitti.” [Depolama].
Spoken: “Ses hazırlanamadı. Yeniden deneyebilir ya da başka bir ses seçebilirsin.” and “Boş yer bitti. Biraz yer aç, sonra yeniden dene.”
While nobody makes the missing part, the line says “Devamı hazırlanamadı”, never “Devamı hazırlanıyor”. At accessibility sizes the capsule shows its words on two lines, without the sign. testAFailureIsExplainedInPlainWordsWithARetry must look for the retry in the main button.

## 9. [must] pm/10, pm/44, pm/57 (“Bölüm 3 / 5”, line already in chapter 4), se/44, se/53, se/57. LibraryPage.swift:59, 73, 77-92, 97-108, 122-238; RecordingStore.swift errorMessage. Mock: /tmp/claude-0/s/552129213223/scratchpad/agents/lead/strip.png, frame 6

**Problem.** The signs say the opposite of the words. A recording heard to its end is “Duraklatıldı”. The progress line contradicts its caption. “Durdur” looks like “stop the voice”. A book with one chapter is called “Metin”. VoiceOver hears “Bitti, yaklaşık 5 sn kaldı”. The critics disagree about the sign for paused and about “Bitti”; both are decided here.

**Fix.** 1. A sign shows the state, never an action. Playing: five bars (VoiceMark .ema, 14 × 11 pt, crimson, still). Paused: pause.fill. Otherwise none. The same signs in the chapter sheet (bars 20 × 16).
2. A recording heard to its end is at rest: grey, with its date, no margin line. “Bitti” only for books, because only there it is remembered.
3. Recording, state or date first, length as in the strip: “Okunuyor · 20 sn · EMA”, “Duraklatıldı · 20 sn · EMA”, “Bugün 09:41 · 20 sn · EMA” (old “0:22 · Çalıyor · EMA”).
4. Book, left: “Bölüm 4 / 5” (with the sign while it is in the player), “5 bölüm” before the first time, “Bitti” in grey. One chapter: “Okunuyor”, “Duraklatıldı”, “1 bölüm”, “Bitti” (old “Çalıyor”, “Metin”). Right: “10 sn kaldı”.
5. Draw the progress line from chapterTimes and readyTimes (in the tree). Clamp the heard end to the chapter the caption names and round it (radius 2 pt).
6. “Hazırlanıyor, %61” only when isPreparingAll. No “Durdur” in the row (83). “Hazırlamayı duraklat” in the “•••” menu and as VoiceOver action (127, old “Hazırlamayı durdur”).
7. Spoken: “Kitap, 5 bölüm, yaklaşık 55 saniye”; “Kitap, hazırlanıyor, yüzde 61, 5 bölüm, yaklaşık 55 saniye”; “Kitap, okunuyor, bölüm 4, toplam 5, yaklaşık 10 saniye kaldı” (or “duraklatıldı”); “Kitap, bitti” and nothing after it; “Okunuyor, 22 saniye, EMA”.
8. 59 “… ne bir başlıkta ne de bir metinde geçiyor.” → “Başlıklarda ve kayıtların metninde “deniz” geçmiyor. Kitapların içinde arama yapılmaz.”
9. RecordingStore “Kayıtlar açılamadı: …” → “Ses dosyaların duruyor, ama listesi okunamadı. Uygulamayı kapatıp yeniden aç.” (the title above it already says “Kayıtlar açılamadı”).

## 10. [must] App/DesignSystem/PlatformStyle.swift pageList(): Kitaplık, Sesler, Ayarlar, Depolama, Tanılama, Telaffuz sözlüğü, Lisanslar. From the code: every picture of the new design is an iPhone

**Problem.** Missed by all four. Only the text page keeps to 680 pt; lists run from edge to edge. On a 13-inch iPad “Ses” would stand at x = 20 and “EMA ›” end at x = 1012, the voice discs would fill the left third, and from page to library the left edge would jump from 176 to 20 pt. Two of these pages, Sesler and Kitaplık, become App Store pictures for the iPad.

**Fix.** Lists use the same column as the text: `.contentMargins(.horizontal, max(0, (width - Metrics.readable) / 2), for: .scrollContent)` in pageList(). This also helps a phone on its side. At regular width the bar title is inline and the large New York title (“Kitaplık”, “Sesler”, “Ayarlar”) is the first row of the column, so title, rows and text share one edge.
Take the iPad pictures upright and on its side and look at them before anything is uploaded to the store.

## 11. [must] pm/20, pm/21, pm/22, pm/25, se/20, se/24, se/65. App/Features/Voices/VoicesPage.swift:21-38, 47-51, 75-100, 152, 156-211, 255-256; DockArea.swift:200

**Problem.** “Bir sese dokun: kendini tanıtır ve seçilir.” is untrue for 18 of the 20 voices on a new phone: they speak, EMA stays chosen, and nothing says how to get them. The button that reads the open text in the new voice stands at the very end and is no longer needed. The discs end nowhere (24 pt before the edge on the large phone, a lone “Erkek 5” on the small one). “Apple sesi” looks like a heading.

**Fix.** 1. 22 → “Bir sese dokun, kendini tanıtsın. Beğendiğini indir, internetsiz çalışır.” The note in 21 (“İndirilen sesler de internetsiz çalışır. …”) goes.
2. After the sample of a voice that is not on the device its ring stays, the line under the pack reads “Kullanmak için indir, 87,7 MB”, and this “İndir” becomes the only crimson button on the page (TileButtonStyle(isMain: true)).
3. Delete 29-34 and canReadAgain: the open text goes on in the chosen voice by itself.
4. Five places of 62 pt, gap = min(20, (width - 310) / 4); a group of four leaves the fifth empty. Accessibility sizes: two equal columns, discs 96 pt.
5. Apple: the same row as EMA, disc 62 pt with five equal bars, name in New York title3, selected like every other voice. 26 “Yalnızca önizleme: kaydedilmez ve paylaşılmaz” → “Cihazın kendi sesi. Okudukları kitaplığa kaydedilmez.”
6. “•••” of a pack like RowMenu: Palette.secondary, offset 12 pt.
7. VoiceOver: label “Kadın 1, Enpe AI” (two packs have a “Kadın 1”), value “indirilmedi”. 192 “Kendini tanıtır ve seçilir” → “Örneğini dinletir ve sesi seçer”; “Kısa bir örnek okur” → “Örneğini dinletir. Seçmek için önce indir.” 159 “Enpe AI indir, 87,7 MB” → “Enpe AI seslerini indir, 87,7 MB”; 161 “Enpe AI indirmeyi yeniden dene” → “Enpe AI seslerini yeniden indir”; 163 “Enpe AI indirmeyi iptal et” → “Enpe AI indirmesini iptal et” (one voice: “sesini”). When “İndir” changes, the focus goes to the name of the pack.
8. 36 “EMA’yı telefonun okuma sesi yap” → “Ekranını EMA okusun”. 152 “… Kayıtların kalır, sesi sonra yeniden indirebilirsin.” → “… Kayıtların kalır. Bu seslerle okunan yarım kitaplar, sesleri yeniden indirince sürer.” 255 “Kabul et ve indir, 87,7 MB” → “Kabul et ve indir”. 256 “Sesi indir” → “Sesleri indir” (one voice: “Sesi indir”). DockArea 200 “Kadın 1 hazır ve seçildi” → “Kadın 1 hazır ve seçili”.

## 12. [must] pm/32-voiceover.png, pm/33, se/68. App/Features/Settings/SystemVoiceSettingsView.swift:76, 106, 128-150, 164-178, 193; SettingsView.swift:24; App/Infrastructure/SystemVoicePublisher.swift:66-70. Menu names checked on Apple's Turkish support pages

**Problem.** The steps name a menu that a Turkish iPhone does not have and leave one tap out; someone going through Settings by ear is stuck there. On an iPad the page speaks of “iPhone”. And nowhere does a blind person learn what this app itself can do for them.

**Fix.** SystemVoiceSettingsView:
128 “EMA, iPhone’un okuma sesi olabilir: …” → “VoiceOver ve Ekranı Seslendir, EMA’nın sesiyle konuşabilir. İnternet gerekmez.”
130 “Sistem sesini dinle” → “EMA’yı dinle”
135 “iPhone bu sesi henüz görmüyor. …” → “EMA henüz sistemin ses listesinde yok. Kurulumdan sonra birkaç dakika sürebilir. Yine de gelmezse cihazını yeniden başlat.”
144 “Erişilebilirlik, sonra VoiceOver’a gir.” → “Erişilebilirlik’e, sonra VoiceOver’a gir.”; “Konuşma’ya, sonra Ses’e gir.” → “Konuşma’ya, sonra Ses’e gir. Ses yoksa önce şu anki sesin adına dokun.”
145, 165 (iOS 26 and later) “Erişilebilirlik’e gir. Oku ve Seslendir’i aç.” → “Erişilebilirlik’e, sonra Oku ve Seslendir’e gir.”
166 (before) “… (bazı sürümlerde Konuşma İçeriği).” → “Erişilebilirlik’e, sonra Seslendirilen İçerik’e gir (bazı sürümlerde Oku ve Seslendir).”
146: end after “… diye ara.” The sentence “Bu sayfaları senin yerine açamam, …” goes.
150 “Listede yoksa uygulamayı bir kez aç ve iPhone’u yeniden başlat.” → “Listede yoksa cihazını yeniden başlat.”
176 → “Enpe AI ve Antalia-2 Mini de listede görünür. EMA’dan biraz geç başlarlar. Bellek yetmezse o cümleyi EMA okur.”
178 → “Enpe AI ya da Antalia-2 Mini seslerini indirirsen VoiceOver’da da kullanabilirsin.”
193 “Adım 1 / 4. …” → “Adım 1: …”
76, 106 “iOS’un” → “iOS’in”
SettingsView 24 “EMA’yı telefonun okuma sesi yap” → “Ekranını EMA okusun”
New last section “Bu uygulamada”: “İki parmakla çift dokun: okuma başlar ya da durur.” / “Metinde Cümleler rotoruyla cümle cümle gez. Çift dokununca oradan okur.” / “Hız düğmesinde yukarı ya da aşağı kaydır: okuma hızı değişir.”
SystemVoicePublisher: 66 → “Bu sürümde kullanılamıyor.” 67 → “Sesler VoiceOver’a eklenemedi. Boş yer olduğundan emin ol, sonra bu seçeneği kapatıp yeniden aç.” 68 → “Kapalı. VoiceOver’da yalnızca EMA görünür.” 69 → “Açık, ama eklenecek ses bulunamadı. Sesleri silip yeniden indir.” 70 → “Açık. 10 ses VoiceOver listesine eklendi, görünmeleri biraz sürebilir.”

## 13. [must] se/14-paylas.png, pm/14-paylas.png; share page of a book that is not ready (no picture). App/Features/Share/ShareSheet.swift:24, 104-130; ExportCoordinator.swift:15, 86

**Problem.** On the share page of an unfinished book VoiceOver says only “Hazır olan, Yüzde 0” and never why nothing can be shared. On the small phone the fourth file type is out of sight and nothing hints at it. A failed export puts lines like “MP4 dosyasında film kutusu (moov) yok.” on the page.

**Fix.** Height as high as the content: `.presentationDetents([.height(content), .large])`; at accessibility sizes only .large.
107 “Paylaşmadan önce kitabın tamamı seslendirilmeli.” → “Kitabı paylaşmak için önce tamamını hazırla.”
111 label “Hazır olan” → the visible sentence (or “Kitap hazırlanıyor”); value “Yüzde 61” → “yüzde 61 hazır”
113 “Duraklat” → “Hazırlamayı duraklat”; 114 “Hazırla” → “Tamamını hazırla”
120 “Bölümler dosyanın içinde; Kitaplar gibi uygulamalar gösterir” → “Kitabın tamamı, bölümleri işaretli”
121 “Her bölüm ayrı dosya; her yerde çalışır” → “Her bölüm ayrı dosya, her yerde çalışır”
122 “Her bölüm ayrı, küçük dosya” → “Her bölüm ayrı dosya, az yer kaplar”
123 “Kayıpsız, büyük dosya” → “Her bölüm ayrı dosya, en yüksek kalite”
ExportCoordinator 15 “Kayıpsız, büyük dosya” → “En yüksek kalite, büyük dosya”
Every technical export failure → “Dosya hazırlanamadı. Yeniden dene ya da başka bir biçim seç.”; the detail goes to Tanılama. Own words only for: no room, video over 3 minutes, book too big for one file.

## 14. [should] Dock.swift:69-74, 276, 427-430; DockArea.swift `.download`; compare pm/04, pm/06. Mock: /tmp/claude-0/s/552129213223/scratchpad/agents/lead/strip.png, frames 3 to 5

**Problem.** Here the tree went the other way than I decide. Under the wave stands the voice's name instead of “Ses”: while it reads, “EMA” stands twice in the strip, and a newcomer does not learn that a voice can be chosen there. Three critics keep “Ses”, one wants the name, and the preview shown to the owner had “Ses”. The whole line above is black now, as loud as the controls; its reason (contrast over coloured rows) has gone with the page fade. A running download puts a second crimson bar right above the slider.

**Fix.** Left slot: the word is always “Ses”. Before reading, the line is “EMA” (New York semibold, black) on the left and “yaklaşık 25 sn” on the right; after a correction “EMA, kaldığın yerden” on the left. Everything else in the line in Palette.secondary (6.6:1 on the plain ground).
The line on a book's page with the chapter name that opens the chapters is good, keep it.
Download row outside “Sesler” only while nothing is heard or prepared, in words without a bar: “Enpe AI iniyor, %40” and “İptal”. While a pack loads the screen does not lock by itself (updateIdleTimer).

## 15. [should] pm/01-bos-sayfa.png, pm/17-geri-al.png, se/60. App/Features/Reader/PageView.swift:200-235 (PagePlaceholder); PageMenu.swift (“Örnek metin ekle”, SleepMenu)

**Problem.** Missed by all four: the greeting of the first day stays for ever. Whoever clears a text after a year reads “Merhaba.” and is offered a first listen (pm/17). In the tree the button became “EMA sesini dinle” (“Kadın 1 sesini dinle”), and the menu got “Örnek metin ekle”, which nobody needs now that the voice introduces itself.

**Fix.** “Merhaba.” (black), the privacy line and the button only until the first recording or book exists. After that the empty page says only “Bir metin yaz, yapıştır ya da dosya aç, sana okuyayım.” in grey.
Button: “Önce sesimi dinle”, while it plays “Durdur”. It plays the sample of the chosen voice and leaves page and library empty (right in the tree).
Take “Örnek metin ekle” out; UI tests type their text. “Uyku zamanlayıcısı” only when the page shows the track or something sounds.

## 16. [should] RootView.swift `.task` (restoreLast, resumeWhereLeft)

**Problem.** Opening yesterday's book at its place is right in the tree, but it happens only after the library has been read. The app first shows “Merhaba.” or an old text and then jumps, and VoiceOver begins with the wrong page.

**Fix.** Decide before the first frame from `player.lastSource` and the saved draft. Until the book is loaded the page is blank paper with the strip, main button switched off. No animation for this change.

## 17. [should] LibraryPage.swift:85, 97-108, 135-143, 165, 208

**Problem.** With VoiceOver a double tap starts the voice and pushes a page, whose first element is spoken over the first words. The “•••” is hidden from Voice Control and Switch Control too, so “show names” offers nothing on a button everybody can see.

**Fix.** While VoiceOver runs a row only reads and pauses and stays under the finger. Hint “Okur” / “Duraklatır”, for books “Kaldığın yerden okur” or “Baştan okur” (old “Çalar ve sayfasını açar”, “Kaldığın yerden çalar ve sayfasını açar”). Action “Sayfasını aç” instead of “Oynat”; add “Metni düzenle” where the text is complete.
Hide “•••” only while VoiceOver runs (accessibilityVoiceOverEnabled); label “Diğer, ‹ad›”, input labels “Diğer”, “Seçenekler”. Input labels of a row: its first two words, then the whole name.

## 18. [should] se/40, se/43, pm/41, pm/43. App/Features/Audiobook/ImportSheet.swift (ChapterRow, ChaptersSheet)

**Problem.** “New York is what is heard” breaks with the names: “Sahil Defteri” and “Vapur” are sans in both chapter lists. The chapter sheet has hairlines above the first and below the last row, unlike every other list. A touch on the chapter being read jumps back to its start; in a long chapter the place is lost.

**Fix.** Chapter names .system(.body, design: .serif) in both lists; the book's name above the chapter sheet .system(.headline, design: .serif) as principal item. `.listSectionSeparator(.hidden)`. Touching the current chapter closes the sheet and goes on where it was.
Lengths as “25 sn”, without “~”. 180 “Şu an burada” → the length like all others. On opening, VoiceOver stands on the current chapter after 0.5 s. At accessibility sizes: only .large, length below the name.

## 19. [should] se/40-kitap-acma.png, se/69; ImportSheet.swift:60, 87, 91, 117, 137; RootView.useAsText()

**Problem.** A short PDF opened as a text now shows every import warning in the strip, also “… Başlamadan bölümleri gözden geçir.”, though the page has no chapters. “okunuyor” means aloud in this app, so a listener waits for sound while a file is opened. The copyright sentence stands cut in the fade right above “Dinle” and warns off people who only want to hear their own book.

**Fix.** 60 “… okunuyor” → “… açılıyor”; 91 “Bölümü okur ve düzeltirsin” → “Bölümün metnini açar”; 117, 137 spoken “5 bölüm, yaklaşık 55 saniye”.
useAsText: 20,000 characters is the right limit. Tell only what is missing: “N sayfa yalnızca resim olduğu için atlandı.”, the line about more than half the pages, “Bir bölüm okunamadığı için atlandı.” Keep these apart from the general warnings in ImportedDocument.
87 “Yalnızca seslendirme hakkına sahip olduğun metinleri kullan.”: ask the owner, it is his legal text. My proposal: out of this sheet and onto the share page of a book as “Telif hakkı başkasındaysa kaydı yalnızca kendin için kullan.” (SpeechUITests.swift:407 looks for the old sentence).

## 20. [should] pm/30, pm/31, pm/34, pm/35, pm/36. SettingsView.swift:39, 40, 48-49, 57, 104; StoragePage.swift:36-46; DiagnosticsPage.swift:18-22; PronunciationDictionaryView.swift:22, 23, 72, 130, 133; VoicePack.swift:67, 96, 122

**Problem.** Groups without a heading look like rows with a forgotten hairline (Depolama, support row, developer mode). “Depolama: Boş” sounds like free space. “Senin (0)” lacks its noun. “Örnek: iPhone, Ayfon.” reads as two examples. “çevrimdışı” stands beside “internetsiz”.

**Fix.** Depolama: all rows in one PageSection. Headings “Destek” above the support row and “Geliştirici” above developer mode. “Yenile” gets arrow.clockwise on the right.
SettingsView: 39 “Sorun bildir” → “GitHub’da sorun bildir”; 40 “Geliştirici Modu açık” → “Geliştirici modu açık”; 49 “EMA Lightning’i Destekle” → “EMA Lightning’i destekle” (UI test 456); 57 “Boş” → “0 MB”; 104 “Posta uygulamasını açar” → “E-posta uygulamasını açar”, “Safari’de açılır” → “Tarayıcıda açılır”.
DiagnosticsPage 22 “Geliştirici Modu” → “Geliştirici modu”.
Dictionary: 22 “Senin (0)” → “Eklediklerin (0)”; 23 “Hazır (158)” → “Hazır liste (158)”; 72 “Nasıl okunacağını sen yaz. Örnek: iPhone, Ayfon.” → “Nasıl okunacağını sen yaz: “iPhone” yerine “ayfon” gibi.”; 130 “Örnek: Ayfon” → “Örnek: ayfon”; 133 “Yalnızca tam kelimeler ve ifadeler eşleşir.” → “Ekli hâlleri de tanınır: iPhone’u, iPhone’dan. Başka bir kelimenin içindeyse uygulanmaz.”
VoicePack: 67 “9 Türkçe ses (4 kadın, 5 erkek). İlk indirmeden sonra çevrimdışı çalışır.” → “9 Türkçe ses: 4 kadın, 5 erkek.”; 96 “Tek (sentetik) erkek Türkçe ses, 48 kHz. …” → “Türkçe bir erkek sesi.”; 122 “8 Türkçe ses (4 kadın, 4 erkek), 24 kHz. …” → “8 Türkçe ses: 4 kadın, 4 erkek. Daha doğal, ama daha ağır.”

## 21. [should] pm/37-destek.png, se/37. App/Features/Support/TipJarView.swift:17, 65, 69, 90-104, 117; TipJarStore.swift:16-24

**Problem.** The one screen that still looks machine-made: three glossy robots on coloured gradients, own type sizes (15/12 pt), hairlines that start at the text. One card asks for money for “Album Gallery”, a name that appears nowhere else in this app. Pictures and card texts were taken over from the owner's site on purpose.

**Fix.** Now, without asking: title 17 pt, line 13 pt, hairlines from the margin (fullWidthSeparator).
17 → “EMA Lightning herkes için ücretsiz ve reklamsız kalır. Destek isteğe bağlı ve tek seferliktir, hiçbir özelliği açmaz. Ödeme App Store üzerinden yapılır.”
65 → “İnternet bağlantısı yok. Bağlanınca yeniden dene.”; 69 “Tekrar dene” → “Yeniden dene”; 117 → “Apple’ın onay ekranını açar.”
Ask the owner before touching pictures and card texts. My proposal: Eka once, about 96 pt, cut out without background, above the first sentence, and three plain rows below. TipJarStore 16 “… seninle ders çalışmaktan yoruldu. …” → “Eka bugün de sana okumaktan yoruldu. Bir çayı hak etti.”; 24 “… Album Gallery’ye destek ol, …” → “Eka’nın anıları kaybolmasın. EMA Lightning’e destek ol, anılarına sahip çık!”

## 22. [should] All pictures: iPhone 15 Pro Max and SE, iOS 26.5 only. pm/24 and se/24 are the same files as 25. scripts/store/pictures.json; UITests/DesignScreenshotTests.swift

**Problem.** The app runs on iOS 17 and later, but its look without Liquid Glass (17, 18) and on iOS 27 has never been seen. The same goes for the iPad, a phone on its side, both paste buttons, a running and a failed download, “Okunan yere dön”, the delete question, a book on the share page, any speed but 1× at large text, and the new sections. The store drafts still show the old faults: a line cut by the strip, a finished book, a grey text after its end.

**Fix.** One more round of pictures with exactly these states, light and dark where colour matters, on iOS 18 and 27 if the runner offers them; otherwise the report says they are unseen. Upload to the store only from a round taken after points 1 to 13 are in.
pictures.json, both sets: “Türkçe, çevrimdışı, doğal bir sesle.” → “Türkçe, internetsiz, doğal bir sesle.”; “Kayıtların ve kitapların yalnızca telefonunda.” → “Kayıtların ve kitapların yalnızca cihazında.”

## 23. [could] pm/23, se/23 (document rows); pm/36, pm/30, se/40 (arrows). VoicesPage.swift PackDocuments; DiagnosticsPanel.swift:13; ImportSheet.swift NavigationLink

**Problem.** Details that do not match: document rows in the download sheet are 41 pt apart with their own darker lines while all others are 52 pt apart; arrows come in black, #5A5A62 and #C5C5C7, the last only 1.7:1.

**Fix.** LinkRow at least 52 pt high, the list's hairline (1 pt, #E8E8E8), none after the last row. One arrow everywhere: chevron.right, footnote semibold, Palette.secondary, also for DisclosureGroup and for the chapter rows of the import sheet (hide the system's indicator there; its modifier needs the 26.1 SDK or later to be safe on iOS 17 and 18).

## Keep

* The reading page: New York 20 pt, the spoken sentence dark and the rest grey, the crimson line in the margin, no line that moves when the sound starts.
* The strip at the same place on every page, main button 60 to 62 pt in its middle, slider everywhere, a word under every sign: Ses, Önceki, Sonraki, Hız, Dosya. No chevrons with “Cümle” instead.
* Paper with hairlines and white space instead of cards, large titles in New York Bold, the library as a table of contents without invented covers.
* Crimson only for the one action and for marks, system red only for “Sil”, green only for switches.
* Every voice can be heard before it is downloaded, with its size beside it; five bars as the face of a voice; the EMA disc as the only large colour area.
* The first person only where EMA speaks: “sana okuyayım”, “Önce sesimi dinle”, “Bir cümleye dokun, oradan okurum.”
* “Kitaplık” as a word instead of an arrow, with swipe and two-finger escape.
* Questions before deleting that name the thing and what goes; errors that say the cause and then the way out.
* One VoiceOver stop per library row, times spoken in words, the announcer that stays quiet while the app itself is heard.
* Decided against, on purpose: a corrected recording does not replace the old one by itself (a loss is worse than a duplicate); no iPhone/iPad word from UIDevice (“cihaz” is enough); no change to the system's search field; “Seç” for many recordings can wait for a later version; the app icon stays as it is.
* In the working tree at 16:33 and right, do not redo. Look: dark accent #F5495F with #FF8F98 for Increase Contrast, also in the wave; switched-off buttons in tile grey; hard upper edge on every page and a whole first line; margin line in the middle of the margin; redrawn voice marks; edges for Increase Contrast.
* In the working tree at 16:33 and right, do not redo. Strip and page: one main button for all states; messages as the top row of one surface with the text-size limit; line 44 pt high, 5 pt of air under the slider, edges at 20 pt; side-by-side strip on a phone on its side; sleep timer in the line; tall sentences followed line by line; touches count only on text; “Düzenle” keeps the place; the “•••” menu is about what the page shows; “Düzenle Yeni •••” for recordings; “Bölüm 3 / 5” in the bar.
* In the working tree at 16:33 and right, do not redo. Behaviour and words: yesterday's book opens at its place; the chosen voice goes on reading; broken texts and books can be resumed; downloads resume; the rotor and the sentence actions; the spoken names of the app (ema, voys ovır); the new texts in SpeechCore, AudiobookJob, VoicePackError, PronunciationStore, PronunciationSyncService and the alerts in RootView.
