# Import fixtures

Small real files used by `DocumentImportFixtureTests` (simulator) and `DocumentCleanupTests` (SpeechCore, Linux/macOS).
Nothing here is bundled into the app; the tests read the files by source path.

| File | Origin | Why it is here |
| --- | --- | --- |
| `gutenberg-1080-a-modest-proposal.txt` | Project Gutenberg eBook #1080 (Jonathan Swift, 1729), downloaded **unmodified** from `gutenberg.org/cache/epub/1080/pg1080.txt` on 2026-12-18 | CRLF line endings, hard-wrapped at 70 columns, licence header and footer (a very common real-world TXT) |
| `gutenberg-844-importance-of-being-earnest.epub` | Project Gutenberg eBook #844 (Oscar Wilde, 1895), **unmodified** `pg844.epub` from the same site | multi-file EPUB 2 with NCX titles, cast list, three acts, boilerplate in first and last file. (#1080's own EPUB was rejected as a fixture: the file Gutenberg serves for it contains no essay text at all.) |
| `swift-multicolumn-toc.pdf` | **Generated** by `scripts/make-import-fixtures.py` from the text of #1080 | title page, contents page with dot leaders and page numbers, two-column pages, running header, "– N –" footer, outline |
| `turkce-sayfa-altbilgi.pdf` | **Generated** by the same script from short original Turkish text written for this repository | Turkish letters, words hyphenated at line ends, "Sayfa N" footer, running header, chapters of only two pages, outline |

Both Project Gutenberg works are public domain in the United States (the files keep their Project Gutenberg licence text
and marker lines, which is the point of the test). The generated PDFs embed DejaVu Serif (Bitstream Vera/DejaVu licence,
free to embed). Regenerate with `python3 scripts/make-import-fixtures.py <pg1080.txt> IntegrationTests/Fixtures`
(needs `reportlab`).

None of these are scanned or encrypted: OCR is not supported and DRM is refused by design.
