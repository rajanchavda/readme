#!/usr/bin/env python3
"""Writes the EPUB and PDF test fixtures into ReadmeTests/Fixtures.

The output is deterministic (fixed seed, fixed zip timestamps), so running this
again only changes the files if this script changed.

Usage: scripts/make_fixtures.py
       scripts/make_fixtures.py --measure DIR   (big PDFs for timing, not committed)
"""
import random
import struct
import zipfile
import zlib
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "ReadmeTests" / "Fixtures"
ZIP_DATE = (2000, 1, 1, 0, 0, 0)
WORDS = (
    "the sea was calm that morning and every sail in the harbour hung still while old "
    "men mended their nets along the quay talking of weather and of ships that never "
    "came home again a gull turned over the water with a slow patient cry"
).split()

CONTAINER = """<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
"""

DRM_ENCRYPTION = """<?xml version="1.0" encoding="UTF-8"?>
<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
            xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
  <enc:EncryptedData>
    <enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes256-cbc"/>
    <enc:CipherData><enc:CipherReference URI="OEBPS/ch1.xhtml"/></enc:CipherData>
  </enc:EncryptedData>
</encryption>
"""

# Font obfuscation, which every reading system undoes with the book's own identifier. It isn't DRM.
OBFUSCATION_ENCRYPTION = """<?xml version="1.0" encoding="UTF-8"?>
<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
            xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
  <enc:EncryptedData>
    <enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>
    <enc:CipherData><enc:CipherReference URI="OEBPS/fixture.ttf"/></enc:CipherData>
  </enc:EncryptedData>
  <enc:EncryptedData>
    <enc:EncryptionMethod Algorithm="http://ns.adobe.com/pdf/enc#RC"/>
    <enc:CipherData><enc:CipherReference URI="OEBPS/other.ttf"/></enc:CipherData>
  </enc:EncryptedData>
</encryption>
"""


def paragraphs(rng, count, words=80):
    return "\n".join(
        "<p>" + " ".join(rng.choice(WORDS) for _ in range(words)) + ".</p>" for _ in range(count)
    )


def xhtml(title, body, head=""):
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en">
<head><title>{title}</title>{head}</head>
<body>
{body}
</body>
</html>
"""


def png(width=120, height=180, rgb=(90, 60, 40)):
    def chunk(kind, data):
        checksum = zlib.crc32(kind + data)
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", checksum)

    row = b"\x00" + bytes(rgb) * width
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(row * height, 9))
        + chunk(b"IEND", b"")
    )


class Chapter:
    def __init__(self, ident, title, content, subsections=(), in_zip=True, linear=True):
        self.ident = ident
        self.title = title
        self.content = content
        self.subsections = subsections  # (title, fragment) pairs nested under the chapter
        self.in_zip = in_zip  # False: named in the manifest but missing from the zip
        self.linear = linear  # False: linear="no" in the spine, as endnotes often are

    @property
    def href(self):
        return f"{self.ident}.xhtml"


def nav_document(chapters):
    def item(chapter):
        nested = ""
        if chapter.subsections:
            links = "".join(
                f'<li><a href="{chapter.href}#{fragment}">{title}</a></li>'
                for title, fragment in chapter.subsections
            )
            nested = f"<ol>{links}</ol>"
        return f'<li><a href="{chapter.href}">{chapter.title}</a>{nested}</li>'

    items = "\n".join(item(chapter) for chapter in chapters if chapter.linear)
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>Contents</title></head>
<body><nav epub:type="toc"><ol>
{items}
</ol></nav></body>
</html>
"""


def package(title, chapters, has_toc, has_cover, extra_manifest, layout=None):
    manifest = [
        f'<item id="{c.ident}" href="{c.href}" media-type="application/xhtml+xml"/>'
        for c in chapters
    ]
    if has_toc:
        manifest.append(
            '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>'
        )
    if has_cover:
        manifest.append(
            '<item id="cover" href="cover.png" media-type="image/png" properties="cover-image"/>'
        )
    manifest.extend(extra_manifest)
    spine = "\n".join(
        f'<itemref idref="{c.ident}"' + ("" if c.linear else ' linear="no"') + "/>" for c in chapters
    )
    manifest_xml = "\n".join(manifest)
    layout_meta = f'\n<meta property="rendition:layout">{layout}</meta>' if layout else ""
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="id">urn:readme:fixture:{title.replace(' ', '-').lower()}</dc:identifier>
<dc:title>{title}</dc:title>
<dc:creator>Fixture Author</dc:creator>
<dc:language>en</dc:language>
<meta property="dcterms:modified">2000-01-01T00:00:00Z</meta>{layout_meta}
</metadata>
<manifest>
{manifest_xml}
</manifest>
<spine>
{spine}
</spine>
</package>
"""


def write_entry(archive, name, data, compress=zipfile.ZIP_DEFLATED):
    info = zipfile.ZipInfo(name, ZIP_DATE)
    info.compress_type = compress
    info.external_attr = 0o644 << 16
    archive.writestr(info, data)


def write_epub(
    name, title, chapters, has_toc=True, has_cover=False, extra_files=None, extra_manifest=(),
    encryption=None, corrupt=(), meta_inf=None, comment=b"", layout=None,
):
    path = OUT / name
    with zipfile.ZipFile(path, "w") as archive:
        archive.comment = comment
        write_entry(archive, "mimetype", "application/epub+zip", zipfile.ZIP_STORED)
        write_entry(archive, "META-INF/container.xml", CONTAINER)
        if encryption:
            write_entry(archive, "META-INF/encryption.xml", encryption)
        for file_name, data in (meta_inf or {}).items():
            write_entry(archive, f"META-INF/{file_name}", data)
        write_entry(
            archive,
            "OEBPS/content.opf",
            package(title, chapters, has_toc, has_cover, extra_manifest, layout),
        )
        if has_toc:
            write_entry(archive, "OEBPS/nav.xhtml", nav_document(chapters))
        if has_cover:
            write_entry(archive, "OEBPS/cover.png", png(), zipfile.ZIP_STORED)
        for chapter in chapters:
            if chapter.in_zip:
                write_entry(archive, f"OEBPS/{chapter.href}", chapter.content)
        for file_name, data in (extra_files or {}).items():
            write_entry(archive, f"OEBPS/{file_name}", data)
        offsets = {
            info.filename: (info.header_offset, info.compress_size)
            for info in archive.infolist()
            if info.filename in {f"OEBPS/{c}" for c in corrupt}
        }
    # Overwrite the compressed bytes in place, so the entry is listed but cannot be inflated.
    with open(path, "r+b") as file:
        for entry, (offset, size) in offsets.items():
            file.seek(offset + 26)
            name_length, extra_length = struct.unpack("<HH", file.read(4))
            file.seek(offset + 30 + name_length + extra_length)
            file.write(b"\xff" * size)


def set_declared_size(path, entry, size=None, compressed_size=None):
    """Changes what the zip's central directory says about an entry, so the entry lies about itself."""
    data = bytearray(path.read_bytes())
    position = data.rfind(b"PK\x01\x02")
    while position >= 0:
        name_length = struct.unpack_from("<H", data, position + 28)[0]
        if bytes(data[position + 46 : position + 46 + name_length]) == entry.encode():
            if compressed_size is not None:
                struct.pack_into("<I", data, position + 20, compressed_size)
            if size is not None:
                struct.pack_into("<I", data, position + 24, size)
            path.write_bytes(data)
            return
        position = data.rfind(b"PK\x01\x02", 0, position)
    raise ValueError(entry)


def long_book():
    rng = random.Random(1)
    chapters = []
    for number in range(1, 41):
        title = f"Chapter {number}"
        body = f"<h1>{title}</h1>\n{paragraphs(rng, 20)}"
        subsections = ()
        if number == 5:
            part = f"{title}, Part Two"
            body += f'\n<h2 id="part-two">{part}</h2>\n{paragraphs(rng, 20)}'
            subsections = ((part, "part-two"),)
        else:
            body += f"\n{paragraphs(rng, 20)}"
        chapters.append(Chapter(f"ch{number}", title, xhtml(title, body), subsections))
    write_epub("long.epub", "Long Fixture Book", chapters, has_cover=True)


def search_book():
    # Known words among the filler: "Elena" three times in the readable chapters and once in the
    # non-linear notes, "Café" once, and "Zanzibar" only in the notes.
    rng = random.Random(7)

    def chapter(ident, title, lines, linear=True):
        body = f"<h1>{title}</h1>\n" + "\n".join(
            f"{paragraphs(rng, 4)}\n<p>{line}</p>" for line in lines
        ) + f"\n{paragraphs(rng, 4)}"
        return Chapter(ident, title, xhtml(title, body), linear=linear)

    chapters = [
        chapter("ch1", "The Harbour", [
            "The girl they called Elena stood at the rail.",
            "Elena had never seen the sea so still.",
        ]),
        chapter("ch2", "The Letter", [
            "They met at the Café Lumière before the bells.",
            "When Elena came down the stairs she found the letter.",
        ]),
        chapter("ch3", "The Road", ["Nobody in the village remembered the road."]),
        chapter("notes", "Notes", ["Elena is a name from Zanzibar."], linear=False),
    ]
    write_epub("search.epub", "Search Fixture Book", chapters)


def big_chapter_book():
    # One very long chapter, as some Gutenberg books have, for search to cross many matches in.
    rng = random.Random(8)
    body = f"<h1>The Whole Book</h1>\n{paragraphs(rng, 1500)}"
    write_epub("big-chapter.epub", "Big Chapter Book", [Chapter("ch1", "The Whole Book", xhtml("The Whole Book", body))])


def short_chapters(rng, count=3):
    return [
        Chapter(
            f"ch{number}",
            f"Chapter {number}",
            xhtml(f"Chapter {number}", f"<h1>Chapter {number}</h1>\n{paragraphs(rng, 12)}"),
        )
        for number in range(1, count + 1)
    ]


def broken_chapter_book():
    """Each failure mode here used to stall foliate's paginator, or could."""
    rng = random.Random(2)
    good = lambda title: xhtml(title, f"<h1>{title}</h1>\n{paragraphs(rng, 12)}")
    chapters = [
        Chapter("ch1", "Good Start", good("Good Start")),
        Chapter("ch2", "Missing File", "", in_zip=False),
        Chapter("ch3", "Malformed", "<html><body><p>Unclosed <b>markup<p>and <i>more"),
        Chapter(
            "ch4",
            "No Body",
            '<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>x</title></head></html>',
        ),
        Chapter("ch5", "Empty File", ""),
        Chapter("ch6", "Corrupt Entry", good("Corrupt Entry")),
        Chapter("ch7", "Good End", good("Good End")),
    ]
    write_epub("broken-chapter.epub", "Broken Chapter Book", chapters, corrupt=["ch6.xhtml"])


def scripted_book():
    script = """
var mark = 'PWNED';
document.title = mark;
try { parent.document.title = mark; } catch (e) {}
try { top.document.title = mark; } catch (e) {}
try { parent.__pwned = true; } catch (e) {}
try { window.webkit.messageHandlers.readme.postMessage(mark); } catch (e) {}
try { parent.webkit.messageHandlers.readme.postMessage(mark); } catch (e) {}
"""
    inline = f"<script>//<![CDATA[\n{script}\n//]]></script>"
    body = (
        '<h1 onclick="parent.__pwned = true">Scripted Chapter</h1>\n'
        '<p>Plain text that should still render.</p>\n'
        '<img src="missing.png" alt="" onerror="parent.__pwned = true; document.title = \'PWNED\'"/>\n'
        '<iframe srcdoc="&lt;script&gt;parent.parent.__pwned = true&lt;/script&gt;"></iframe>\n'
    )
    head = inline + '<script src="evil.js"></script>'
    content = xhtml("Scripted Chapter", body, head).replace(
        "<body>", "<body onload=\"parent.__pwned = true; document.title = 'PWNED'\">"
    )
    write_epub(
        "scripted.epub",
        "Scripted Book",
        [Chapter("ch1", "Scripted Chapter", content)],
        extra_files={"evil.js": script},
        extra_manifest=['<item id="evil" href="evil.js" media-type="application/javascript"/>'],
    )


def remote_image_book():
    body = (
        "<h1>Remote Image</h1>\n"
        '<p><img id="remote" src="https://www.apple.com/favicon.ico" alt=""/></p>\n'
    )
    write_epub(
        "remote-image.epub",
        "Remote Image Book",
        [Chapter("ch1", "Remote Image", xhtml("Remote Image", body))],
    )


def link_hints_book():
    """Hints that may open connections without passing the content rule list."""
    hints = (
        '<link rel="preconnect" href="https://www.apple.com/"/>'
        '<link rel="DNS-Prefetch" href="https://www.apple.com/"/>'
        '<link rel="prefetch" href="https://www.apple.com/a"/>'
        '<link rel="preload stylesheet" as="style" href="https://www.apple.com/b.css"/>'
    )
    head = hints + '<link rel="stylesheet" href="style.css"/>'
    body = (
        "<h1>Link Hints</h1>\n"
        "<p>Plain text.</p>\n"
        '<iframe id="inner" src="inner.xhtml"></iframe>\n'
    )
    write_epub(
        "link-hints.epub",
        "Link Hints Book",
        [Chapter("ch1", "Link Hints", xhtml("Link Hints", body, head))],
        extra_files={
            "style.css": "h1 { color: rgb(1, 2, 3); }\n",
            "inner.xhtml": xhtml("Inner", "<p>Inner.</p>", hints),
        },
        extra_manifest=[
            '<item id="style" href="style.css" media-type="text/css"/>',
            '<item id="inner" href="inner.xhtml" media-type="application/xhtml+xml"/>',
        ],
    )


def drm_book():
    rng = random.Random(3)
    cipher = rng.randbytes(8192)
    write_epub(
        "drm.epub",
        "DRM Book",
        [Chapter("ch1", "Locked", cipher)],
        encryption=DRM_ENCRYPTION,
    )


def locked_books():
    """Books that must be turned away as protected, each in a different way."""
    encryption = "META-INF/encryption.xml"

    def make(name, **options):
        write_epub(name, "Locked", short_chapters(random.Random(9)), **options)
        return OUT / name

    make("drm-bad-xml.epub", encryption="<encryption><unclosed")
    set_declared_size(
        make("drm-bad-size.epub", encryption=DRM_ENCRYPTION), encryption, size=len(DRM_ENCRYPTION) + 7)
    # Claims to inflate to nearly 4 GB, which must never be allocated.
    set_declared_size(
        make("drm-bomb.epub", encryption=DRM_ENCRYPTION), encryption, size=0xFFFFFFF0)
    # Claims to be stored beyond the end of the file.
    set_declared_size(
        make("drm-past-end.epub", encryption=DRM_ENCRYPTION), encryption, compressed_size=500_000)
    make("drm-rights.epub", meta_inf={"rights.xml": "<rights/>"})
    make("drm-lcp.epub", meta_inf={"license.lcpl": "{}"})
    make("drm-sinf.epub", meta_inf={"sinf.xml": "<sinf/>"})


def comment_book():
    """A good book whose zip comment holds what looks like an end record."""
    write_epub(
        "pk-comment.epub", "Comment Book", short_chapters(random.Random(10)),
        comment=b"PK\x05\x06" + b"x" * 30)


def obfuscated_book():
    """Obfuscated fonts and nothing else listed as encrypted, so it must open as an ordinary book."""
    write_epub(
        "obfuscated.epub",
        "Obfuscated Fonts Book",
        short_chapters(random.Random(8)),
        encryption=OBFUSCATION_ENCRYPTION,
    )


def plain_zip():
    """A zip that holds no book: no mimetype and no container.xml."""
    with zipfile.ZipFile(OUT / "plain-zip.epub", "w") as archive:
        write_entry(archive, "notes/hello.txt", "Hello, this is not a book.\n")


def spreads_book():
    """Chapters of rising length, so several of them end on a half-empty two-page spread."""
    rng = random.Random(7)
    chapters = []
    for number, count in enumerate((3, 5, 7, 9, 11, 13, 15), start=1):
        title = f"Chapter {number}"
        chapters.append(
            Chapter(f"ch{number}", title, xhtml(title, f"<h1>{title}</h1>\n{paragraphs(rng, count)}"))
        )
    write_epub("spreads.epub", "Spreads Book", chapters)


def tiny_font():
    """A TrueType font whose every printable character is one wide box.

    It's far wider than any system font, so text reflows visibly if the font arrives late.
    """
    units = 1000
    box = struct.pack(">hhhhh", 1, 0, 0, 800, 700)  # one contour and its bounds
    box += struct.pack(">HH", 3, 0)  # last point of the contour, no instructions
    box += bytes([0x01] * 4)  # four on-curve points with 16-bit coordinates
    box += struct.pack(">hhhh", 0, 800, 0, -800)  # x deltas
    box += struct.pack(">hhhh", 0, 0, 700, 0)  # y deltas
    box += b"\x00" * (-len(box) % 4)
    segments = struct.pack(
        ">HHHHHHHHHHHHHHHH",
        4, 16 + 16, 0,  # format, length, language
        4, 4, 1, 0,  # twice the segment count, then the search fields
        126, 0xFFFF,  # segment ends
        0,  # reserved
        32, 0xFFFF,  # segment starts
        (1 - 32) & 0xFFFF, 1,  # id deltas, so all of 32 to 126 map to glyph 1
        0, 0,  # range offsets
    )
    cmap = struct.pack(">HHHHI", 0, 1, 3, 1, 12) + segments
    name_text = "Fixture".encode("utf-16-be")
    name = struct.pack(">HHH", 0, 2, 6 + 24)
    name += struct.pack(">HHHHHH", 3, 1, 0x409, 1, len(name_text), 0)
    name += struct.pack(">HHHHHH", 3, 1, 0x409, 4, len(name_text), 0)
    name += name_text
    head = struct.pack(
        ">IIIIHHQQhhhhHHhhh",
        0x00010000, 0x00010000, 0, 0x5F0F3CF5, 0, units, 0, 0,
        0, 0, 800, 700, 0, 8, 2, 0, 0,
    )
    hhea = struct.pack(
        ">IhhhHhhhhhhhhhhhH",
        0x00010000, 800, -200, 0, units, 0, 0, 800, 1, 0, 0, 0, 0, 0, 0, 0, 2,
    )
    maxp = struct.pack(">IHHHHHHHHHHHHHH", 0x00010000, 2, 4, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0)
    os2 = struct.pack(
        ">HhHHHhhhhhhhhhhh10sIIII4sHHHhhhHH",
        1, units, 400, 5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, b"\x00" * 10, 0, 0, 0, 0,
        b"NONE", 0x40, 32, 126, 800, -200, 0, 800, 200,
    ) + struct.pack(">II", 1, 0)
    post = struct.pack(">IIhhIIIII", 0x00030000, 0, -100, 50, 0, 0, 0, 0, 0)
    tables = {
        b"OS/2": os2,
        b"cmap": cmap,
        b"glyf": box,
        b"head": head,
        b"hhea": hhea,
        b"hmtx": struct.pack(">HhHh", units, 0, units, 0),
        b"loca": struct.pack(">HHH", 0, 0, len(box) // 2),
        b"maxp": maxp,
        b"name": name,
        b"post": post,
    }

    def checksum(data):
        padded = data + b"\x00" * (-len(data) % 4)
        return sum(struct.unpack(f">{len(padded) // 4}I", padded)) & 0xFFFFFFFF

    directory = struct.pack(">IHHHH", 0x00010000, len(tables), 128, 3, len(tables) * 16 - 128)
    offset = len(directory) + 16 * len(tables)
    body = b""
    for tag, data in tables.items():
        directory += struct.pack(">4sIII", tag, checksum(data), offset + len(body), len(data))
        body += data + b"\x00" * (-len(data) % 4)
    font = bytearray(directory + body)
    # head's checkSumAdjustment, which is taken over the whole file.
    head_offset = offset + sum(
        len(data) + (-len(data) % 4) for tag, data in tables.items() if tag < b"head"
    )
    struct.pack_into(">I", font, head_offset + 8, (0xB1B0AFBA - checksum(bytes(font))) & 0xFFFFFFFF)
    return bytes(font)


def late_resources_book():
    """Everything here can land after navigation: a web font and large images with no set size."""
    rng = random.Random(8)
    chapters = []
    for number in range(1, 4):
        title = f"Chapter {number}"
        body = (
            f"<h1>{title}</h1>\n{paragraphs(rng, 2)}\n"
            f'<p><img src="plate{number}.png" alt=""/></p>\n{paragraphs(rng, 6)}\n'
            # Not waited for by the chapter's load event, and it moves the text after it.
            f'<p><img loading="lazy" src="plate{number}.png" alt=""/></p>\n{paragraphs(rng, 3)}\n'
            f'<p><svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 300 300">'
            f'<image href="plate{number}.png" width="300" height="300"/></svg></p>\n'
            f"{paragraphs(rng, 2)}"
        )
        head = '<link rel="stylesheet" href="fixture.css"/>'
        chapters.append(Chapter(f"ch{number}", title, xhtml(title, body, head)))
    plates = {
        # Large enough to take a while to decode, though one colour keeps the file small.
        f"plate{number}.png": png(4000, 3000, (40 * number, 90, 200 - 40 * number))
        for number in range(1, 4)
    }
    write_epub(
        "late-resources.epub",
        "Late Resources Book",
        chapters,
        extra_files={
            **plates,
            "fixture.ttf": tiny_font(),
            "fixture.css": (
                '@font-face { font-family: "Fixture"; src: url("fixture.ttf"); }\n'
                'body { font-family: "Fixture", serif; }\n'
            ),
        },
        extra_manifest=[
            *(
                f'<item id="plate{number}" href="plate{number}.png" media-type="image/png"/>'
                for number in range(1, 4)
            ),
            '<item id="font" href="fixture.ttf" media-type="font/ttf"/>',
            '<item id="css" href="fixture.css" media-type="text/css"/>',
        ],
    )


def wide_content_book():
    """Content that won't wrap by itself, as real books have: verse set in <pre>, a long web
    address, a very long word, text held on one line, a wide table and a fixed-width block, with
    the book's own styles asking for no wrapping."""
    rng = random.Random(7)
    verse = "\n".join(
        "     " + " ".join(rng.choice(WORDS) for _ in range(14)) for _ in range(6)
    )
    risky = [
        f"<pre>{verse}</pre>",
        "<p>See https://www.gutenberg.org/ebooks/2701/the-whole-of-the-project-gutenberg-license-"
        "included-with-this-ebook-or-online-at-www.gutenberg.org/license for more.</p>",
        "<p>Pneumonoultramicroscopicsilicovolcanoconiosisandantidisestablishmentarianismtogether"
        "withfloccinaucinihilipilification is a word.</p>",
        '<p><span style="white-space: nowrap">'
        + " ".join(rng.choice(WORDS) for _ in range(24)) + "</span></p>",
        '<p class="nowrap">' + " ".join(rng.choice(WORDS) for _ in range(30)) + "</p>",
        '<table width="900"><tr>'
        + "".join(f"<td>{' '.join(rng.choice(WORDS) for _ in range(6))}</td>" for _ in range(6))
        + "</tr></table>",
        '<div style="width: 900px">' + " ".join(rng.choice(WORDS) for _ in range(40)) + "</div>",
    ]
    head = (
        "<style>pre { white-space: pre; } p { overflow-wrap: normal; word-break: keep-all; } "
        ".nowrap { white-space: nowrap; }</style>"
    )
    chapters = []
    for number in range(1, 4):
        title = f"Chapter {number}"
        parts = [f"<h1>{title}</h1>"]
        for block in risky:
            parts.append(paragraphs(rng, 2, words=60))
            parts.append(block)
        parts.append(paragraphs(rng, 2, words=60))
        chapters.append(Chapter(f"ch{number}", title, xhtml(title, "\n".join(parts), head)))
    write_epub("wide-content.epub", "Wide Content Book", chapters)


def write_pdf(path, objects, info=None, trailer_extra=b"", prefix=b""):
    """Writes a PDF whose objects are numbered from 1 in order. Object 1 must be the catalog.

    Each object is bytes: the object's body, without `n 0 obj` and `endobj`. `prefix` goes before
    the `%PDF-` header, as some writers put junk there.
    """
    out = bytearray(prefix + b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n")
    offsets = []
    for number, body in enumerate(objects, start=1):
        offsets.append(len(out))
        out += b"%d 0 obj\n" % number + body + b"\nendobj\n"
    trailer = b"/Size %d /Root 1 0 R" % (len(objects) + 1)
    if info is not None:
        offsets.append(len(out))
        info_number = len(objects) + 1
        out += b"%d 0 obj\n" % info_number + info + b"\nendobj\n"
        trailer = b"/Size %d /Root 1 0 R /Info %d 0 R" % (info_number + 1, info_number)
    trailer += trailer_extra
    xref = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(offsets) + 1)
    for offset in offsets:
        out += b"%010d 00000 n \n" % offset
    out += b"trailer\n<< " + trailer + b" >>\nstartxref\n%d\n%%%%EOF\n" % xref
    path.write_bytes(bytes(out))


def pdf_stream(data, extra=b""):
    return b"<< /Length %d %s>>\nstream\n" % (len(data), extra) + data + b"\nendstream"


def pdf_pages(page_contents, resources):
    """Catalog, page tree and one page per content stream, on US Letter pages.

    Objects: 1 catalog, 2 pages, then for each page its page object and its content stream. The
    caller appends the shared resources after them, from number `first_after_pages(count)`.
    """
    count = len(page_contents)
    if isinstance(resources, bytes):
        resources = [resources] * count
    kids = b" ".join(b"%d 0 R" % (3 + 2 * i) for i in range(count))
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [%s] /Count %d >>" % (kids, count),
    ]
    for i, content in enumerate(page_contents):
        objects.append(
            b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources %s /Contents %d 0 R >>"
            % (resources[i], 4 + 2 * i)
        )
        objects.append(pdf_stream(content))
    return objects


def first_after_pages(count):
    return 3 + 2 * count


def text_pdf(name, pages):
    """Pages of Helvetica and Times, which the PDF doesn't embed, so PDF.js draws them from standard_fonts/."""
    contents = [
        b"BT /F1 28 Tf 72 700 Td (Page %d of the spike) Tj ET\n"
        b"BT /F2 14 Tf 72 660 Td (The sea was calm that morning and every sail hung still.) Tj ET"
        % (n + 1)
        for n in range(pages)
    ]
    font = first_after_pages(pages)
    objects = pdf_pages(contents, b"<< /Font << /F1 %d 0 R /F2 %d 0 R >> >>" % (font, font + 1))
    objects.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
    objects.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Times-Roman /Encoding /WinAnsiEncoding >>")
    write_pdf(OUT / name, objects, b"<< /Title (Spike Text) /Author (Readme Fixtures) >>")


def cjk_pdf():
    """Japanese in a font the PDF doesn't embed, encoded UniJIS-UCS2-H, so PDF.js needs cmaps/."""
    hex_text = "日本語のテキスト".encode("utf-16-be").hex().upper().encode()
    font = first_after_pages(1)
    objects = pdf_pages([b"BT /F1 36 Tf 72 680 Td <%s> Tj ET" % hex_text], b"<< /Font << /F1 %d 0 R >> >>" % font)
    objects.append(
        b"<< /Type /Font /Subtype /Type0 /BaseFont /KozMinPr6N-Regular /Encoding /UniJIS-UCS2-H "
        b"/DescendantFonts [%d 0 R] >>" % (font + 1)
    )
    objects.append(
        b"<< /Type /Font /Subtype /CIDFontType0 /BaseFont /KozMinPr6N-Regular "
        b"/CIDSystemInfo << /Registry (Adobe) /Ordering (Japan1) /Supplement 6 >> "
        b"/FontDescriptor %d 0 R /DW 1000 >>" % (font + 2)
    )
    objects.append(
        b"<< /Type /FontDescriptor /FontName /KozMinPr6N-Regular /Flags 4 "
        b"/FontBBox [0 -200 1000 900] /ItalicAngle 0 /Ascent 880 /Descent -120 /CapHeight 700 /StemV 80 >>"
    )
    write_pdf(OUT / "spike-cjk.pdf", objects, b"<< /Title (Spike CJK) >>")


def halves_png(width, height):
    """Red on the left half, blue on the right, so a decoded image can be checked by its pixels."""
    rows = b""
    for _ in range(height):
        rows += b"\x00" + (b"\xd0\x20\x20" * (width // 2)) + (b"\x20\x30\xd0" * (width - width // 2))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b"")


def jpx_pdf():
    """One JPEG 2000 image, which PDF.js decodes with wasm/openjpeg.wasm.

    sips makes the JPEG 2000 file, so this only runs on a Mac; the PDF is committed.
    """
    import shutil
    import subprocess
    import tempfile

    if shutil.which("sips") is None:
        print("skipping spike-jpx.pdf: needs sips")
        return
    with tempfile.TemporaryDirectory(dir=Path(__file__).resolve().parent.parent / "scratchpad") as work:
        source, target = Path(work) / "halves.png", Path(work) / "halves.jp2"
        source.write_bytes(halves_png(200, 200))
        subprocess.run(["sips", "-s", "format", "jp2", str(source), "--out", str(target)], check=True, capture_output=True)
        jpx = target.read_bytes()
    image = first_after_pages(1)
    objects = pdf_pages([b"q 400 0 0 400 106 196 cm /Im0 Do Q"], b"<< /XObject << /Im0 %d 0 R >> >>" % image)
    objects.append(pdf_stream(jpx, b"/Type /XObject /Subtype /Image /Width 200 /Height 200 /Filter /JPXDecode "))
    write_pdf(OUT / "spike-jpx.pdf", objects, b"<< /Title (Spike JPX) >>")


def book_pdf_objects(pages, title):
    """Pages of Helvetica, each with its number and a line of text, for the import fixtures."""
    contents = [
        b"BT /F1 28 Tf 72 700 Td (%s) Tj ET\n"
        b"BT /F1 14 Tf 72 660 Td (Page %d. The sea was calm that morning and every sail hung still.) Tj ET"
        % (title, n + 1)
        for n in range(pages)
    ]
    font = first_after_pages(pages)
    objects = pdf_pages(contents, b"<< /Font << /F1 %d 0 R >> >>" % font)
    objects.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
    return objects


def rc4(key, data):
    s = list(range(256))
    j = 0
    for i in range(256):
        j = (j + s[i] + key[i % len(key)]) % 256
        s[i], s[j] = s[j], s[i]
    out = bytearray()
    i = j = 0
    for byte in data:
        i = (i + 1) % 256
        j = (j + s[i]) % 256
        s[i], s[j] = s[j], s[i]
        out.append(byte ^ s[(s[i] + s[j]) % 256])
    return bytes(out)


# The padding of the standard security handler (ISO 32000-1, 7.6.3.3).
PDF_PAD = bytes.fromhex("28bf4e5e4e758a4164004e56fffa01082e2e00b6d0683e802f0ca9fe6453697a")


def encrypted_pdf(name, user_password, owner_password, title, author):
    """Encrypted with the standard handler, revision 2 (RC4, 40-bit key), as PDF.js reads it.

    An empty user password opens with no prompt (owner password only); any other needs entering.
    """
    import hashlib

    def padded(password):
        return (password + PDF_PAD)[:32]

    file_id = hashlib.md5(name.encode()).digest()
    permissions = -44
    owner_key = hashlib.md5(padded(owner_password)).digest()[:5]
    owner_entry = rc4(owner_key, padded(user_password))
    key = hashlib.md5(padded(user_password) + owner_entry + struct.pack("<i", permissions) + file_id).digest()[:5]
    user_entry = rc4(key, PDF_PAD)

    def object_key(number):
        return hashlib.md5(key + struct.pack("<I", number)[:3] + b"\x00\x00").digest()[:10]

    pages = 2
    objects = book_pdf_objects(pages, title)
    # Each page's content stream, numbered 4, 6, …, is encrypted with its own object's key.
    for i in range(pages):
        number = 4 + 2 * i
        plain = objects[number - 1].split(b"stream\n", 1)[1].rsplit(b"\nendstream", 1)[0]
        objects[number - 1] = pdf_stream(rc4(object_key(number), plain))
    # The encryption dictionary isn't encrypted. write_pdf numbers Info after it.
    objects.append(b"<< /Filter /Standard /V 1 /R 2 /O <%s> /U <%s> /P %d >>"
                   % (owner_entry.hex().encode(), user_entry.hex().encode(), permissions))
    encrypt_number = len(objects)
    info_number = encrypt_number + 1

    def string(text):
        return b"<" + rc4(object_key(info_number), text).hex().encode() + b">"

    info = b"<< /Title %s /Author %s >>" % (string(title), string(author))
    trailer = b" /Encrypt %d 0 R /ID [<%s> <%s>]" % (encrypt_number, file_id.hex().encode(), file_id.hex().encode())
    write_pdf(OUT / name, objects, info, trailer)


def import_pdfs():
    """The PDFs the import tests read: a plain one, the locked kinds and a renamed text file."""
    write_pdf(OUT / "pdf-text.pdf", book_pdf_objects(3, b"The Calm Sea"),
              b"<< /Title (The Calm Sea) /Author (Ada Mariner) >>")
    # Junk before the header, which readers allow within the first 1,024 bytes.
    write_pdf(OUT / "pdf-late-header.pdf", book_pdf_objects(1, b"Late Header"),
              b"<< /Title (Late Header) >>", prefix=b"\x00" * 600)
    write_pdf(OUT / "pdf-no-title.pdf", book_pdf_objects(1, b"No Title"))
    encrypted_pdf("pdf-password.pdf", b"secret", b"owner", b"Locked Away", b"Ada Mariner")
    encrypted_pdf("pdf-owner-only.pdf", b"", b"owner", b"Open To All", b"Ada Mariner")
    # Adobe ADEPT: the encryption dictionary names Adobe's handler. Nothing in it is really
    # encrypted, as Readme refuses it before reading any further.
    objects = book_pdf_objects(1, b"Adept")
    objects.append(b"<< /Filter /EBX_HANDLER /V 2 /R 3 /Length 128 /EBX_BOOKID (urn:uuid:0) >>")
    write_pdf(OUT / "pdf-adept.pdf", objects, None, b" /Encrypt %d 0 R" % len(objects))
    (OUT / "pdf-renamed-text.pdf").write_text("Notes for the trip.\nTake the blue bag.\n")


def roman(number):
    numerals = [(10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i")]
    out = ""
    for value, letters in numerals:
        while number >= value:
            out += letters
            number -= value
    return out


def reading_pdf(name, pages, title, front_matter=0, outline=False, links=False):
    """Pages of Helvetica for the reading tests, each saying which sheet it is and its printed label.

    With `front_matter`, the first pages are labelled i, ii, ... and the rest 1, 2, ... (/PageLabels).
    With `outline`, a three-level outline: Front Matter (sheet 1), Part One (sheet 5) holding
    Chapter 1 (sheet 5) holding Section 1.1 (sheet 6), then Chapter 2 (sheet 9, by the named
    destination `chapter-two`). With `links`, sheet 2 links to sheet 7 directly, to `chapter-two` by
    name, and to a web address, which the reader must not follow.
    """
    labels = [roman(n + 1) if n < front_matter else str(n + 1 - front_matter) for n in range(pages)]
    contents = []
    for n in range(pages):
        lines = [b"BT /F1 28 Tf 72 700 Td (Sheet %d, page %s) Tj ET" % (n + 1, labels[n].encode())]
        for row in range(4):
            lines.append(b"BT /F1 14 Tf 72 %d Td (Line %d of sheet %d. The tide came in slowly over the flats.) Tj ET"
                         % (640 - 24 * row, row + 1, n + 1))
        if links and n == 1:
            lines.append(b"BT /F1 14 Tf 72 500 Td (Go to sheet seven) Tj ET")
            lines.append(b"BT /F1 14 Tf 72 460 Td (Go to chapter two) Tj ET")
            lines.append(b"BT /F1 14 Tf 72 420 Td (Visit the harbour website) Tj ET")
        contents.append(b"\n".join(lines))
    font = first_after_pages(pages)
    objects = pdf_pages(contents, b"<< /Font << /F1 %d 0 R >> >>" % font)
    objects.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
    page_ref = lambda n: b"%d 0 R" % (3 + 2 * n)
    catalog = b"/Type /Catalog /Pages 2 0 R"
    if front_matter:
        catalog += b" /PageLabels << /Nums [0 << /S /r >> %d << /S /D >>] >>" % front_matter
    if links:
        annotations = []
        for rect, action in [
            (b"[72 495 260 515]", b"/Dest [%s /Fit]" % page_ref(6)),
            (b"[72 455 260 475]", b"/Dest (chapter-two)"),
            (b"[72 415 300 435]", b"/A << /S /URI /URI (https://example.com/harbour) >>"),
        ]:
            objects.append(b"<< /Type /Annot /Subtype /Link /Rect %s /Border [0 0 0] %s >>" % (rect, action))
            annotations.append(b"%d 0 R" % len(objects))
        page = 2 + 2 * 1
        objects[page] = objects[page][:-2] + b" /Annots [%s] >>" % b" ".join(annotations)
    if outline or links:
        catalog += b" /Names << /Dests << /Names [(chapter-two) [%s /Fit]] >> >>" % page_ref(8)
    if outline:
        # Numbered after the font and any links: root, then each item.
        root = len(objects) + 1
        items = ["front", "part", "chapter1", "section", "chapter2"]
        number = {item: root + 1 + i for i, item in enumerate(items)}
        ref = lambda item: b"%d 0 R" % number[item]
        objects.append(b"<< /Type /Outlines /First %s /Last %s /Count 2 >>" % (ref("front"), ref("part")))
        objects.append(b"<< /Title (Front Matter) /Parent %d 0 R /Next %s /Dest [%s /Fit] >>"
                       % (root, ref("part"), page_ref(0)))
        objects.append(b"<< /Title (Part One) /Parent %d 0 R /Prev %s /First %s /Last %s /Count 2 /Dest [%s /Fit] >>"
                       % (root, ref("front"), ref("chapter1"), ref("chapter2"), page_ref(4)))
        objects.append(b"<< /Title (Chapter 1) /Parent %s /Next %s /First %s /Last %s /Count 1 /Dest [%s /Fit] >>"
                       % (ref("part"), ref("chapter2"), ref("section"), ref("section"), page_ref(4)))
        objects.append(b"<< /Title (Section 1.1) /Parent %s /Dest [%s /XYZ 72 640 null] >>"
                       % (ref("chapter1"), page_ref(5)))
        objects.append(b"<< /Title (Chapter 2) /Parent %s /Prev %s /Dest (chapter-two) >>"
                       % (ref("part"), ref("chapter1")))
        catalog += b" /Outlines %d 0 R" % root
    objects[0] = b"<< " + catalog + b" >>"
    write_pdf(OUT / name, objects, b"<< /Title (%s) /Author (Ada Mariner) >>" % title)


def reading_pdfs():
    """The PDFs the reading tests turn through: a 12-page book with labels, an outline and links,
    and a plain 10-page one, whose last spread is a single page well short of 95% of the way."""
    reading_pdf("pdf-book.pdf", 12, b"Tides and Flats", front_matter=4, outline=True, links=True)
    reading_pdf("pdf-short.pdf", 10, b"Ten Sheets")


def astral_pdf():
    """One line whose first three letters read, as text, as U+1D400 (MATHEMATICAL BOLD CAPITAL A),
    beyond the Basic Multilingual Plane, as math PDFs' text often does: drawn as Helvetica's "A",
    read through the font's /ToUnicode map. A search match after them must still glow on its words."""
    cmap = (b"/CIDInit /ProcSet findresource begin 12 dict begin begincmap\n"
            b"/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def\n"
            b"/CMapName /Readme-Astral def /CMapType 2 def\n"
            b"1 begincodespacerange <00> <FF> endcodespacerange\n"
            b"1 beginbfrange <20> <7E> <0020> endbfrange\n"
            b"1 beginbfchar <41> <D835DC00> endbfchar\n"
            b"endcmap CMapName currentdict /CMap defineresource pop end end")
    objects = pdf_pages([b"BT /F1 18 Tf 72 700 Td (AAA The tide came in slowly.) Tj ET"],
                        b"<< /Font << /F1 %d 0 R >> >>" % first_after_pages(1))
    font = first_after_pages(1)
    objects.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding "
                   b"/ToUnicode %d 0 R >>" % (font + 1))
    objects.append(pdf_stream(cmap))
    write_pdf(OUT / "pdf-astral.pdf", objects, b"<< /Title (Bold Letters) >>")


def dense_pdf():
    """One page of 150 short lines, one text item each: more than PDF.js reads into a page's text
    layer in one go (100 items), so the layer is drawn in parts, with the same words on every line."""
    lines = [b"BT /F1 4 Tf 72 %d Td (Row %d. The tide came in.) Tj ET" % (770 - 5 * n, n + 1) for n in range(150)]
    objects = pdf_pages([b"\n".join(lines)], b"<< /Font << /F1 %d 0 R >> >>" % first_after_pages(1))
    objects.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
    write_pdf(OUT / "pdf-dense.pdf", objects, b"<< /Title (Dense Rows) >>")


def scan_pdf(name, pages, title, ocr=False):
    """Pages that are each one picture, as a scanner makes them, and no text: the reader says it
    has none to search or highlight (Phase 5.5). With `ocr`, each page also has the words on it as
    invisible text over the picture (render mode 3), as OCR software adds, which search finds."""
    width, height = 170, 220
    rows = b""
    for y in range(height):
        rows += bytes(235 - (40 if (y // 12) % 3 == 0 and 20 < x < width - 20 else 0) for x in range(width) for _ in range(3))
    image = zlib.compress(rows, 9)
    contents = []
    for n in range(pages):
        content = b"q 612 0 0 792 0 0 cm /Im0 Do Q"
        if ocr:
            content += (b"\nBT 3 Tr /F1 14 Tf 72 700 Td (Scanned sheet %d. The harbour lights came on at dusk.) Tj ET"
                        % (n + 1))
        contents.append(content)
    image_number = first_after_pages(pages)
    resources = b"<< /XObject << /Im0 %d 0 R >> /Font << /F1 %d 0 R >> >>" % (image_number, image_number + 1)
    objects = pdf_pages(contents, resources)
    objects.append(pdf_stream(image, b"/Type /XObject /Subtype /Image /Width %d /Height %d /ColorSpace /DeviceRGB "
                              b"/BitsPerComponent 8 /Filter /FlateDecode " % (width, height)))
    objects.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
    write_pdf(OUT / name, objects, b"<< /Title (%s) >>" % title)


def scan_pdfs():
    scan_pdf("pdf-scan.pdf", 6, b"Harbour Scans")
    scan_pdf("pdf-scan-ocr.pdf", 6, b"Harbour Scans Read", ocr=True)


def poster_pdf():
    """One poster-sized page, 36 by 48 inches, for the render cap (Phase 4.3): drawn whole at 400% it
    would be a canvas of hundreds of millions of pixels. A dark band across its top and words in two
    corners, so a drawing that came out blank or cut off shows."""
    width, height = 2592, 3456
    content = (
        b"0.2 0.3 0.5 rg 0 %d %d 300 re f\n" % (height - 300, width)
        + b"BT /F1 120 Tf 100 %d Td (Poster top left) Tj ET\n" % (height - 500)
        + b"BT /F1 120 Tf %d 120 Td (Poster bottom right) Tj ET" % (width - 1300)
    )
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %d %d] /Resources << /Font << /F1 5 0 R >> >> "
        b"/Contents 4 0 R >>" % (width, height),
        pdf_stream(content),
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
    ]
    write_pdf(OUT / "pdf-poster.pdf", objects, b"<< /Title (Harbour Poster) >>")


def sized_pdf(sizes, page_extra=lambda n: b"", content=None):
    """One page per (width, height), each saying which sheet it is in Helvetica. `page_extra(n)`
    adds keys to page n's dictionary; `content(n, width, height)` replaces its content stream."""
    count = len(sizes)
    font = 3 + 2 * count
    kids = b" ".join(b"%d 0 R" % (3 + 2 * i) for i in range(count))
    objects = [b"<< /Type /Catalog /Pages 2 0 R >>", b"<< /Type /Pages /Kids [%s] /Count %d >>" % (kids, count)]
    for n, (width, height) in enumerate(sizes):
        objects.append(b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %d %d] /Resources << /Font << /F1 %d 0 R >> >> "
                       b"/Contents %d 0 R%s >>" % (width, height, font, 4 + 2 * n, page_extra(n)))
        text = content(n, width, height) if content else (
            b"BT /F1 28 Tf 72 %d Td (Sheet %d, %d by %d) Tj ET\n"
            b"BT /F1 14 Tf 72 %d Td (The tide came in slowly over the flats.) Tj ET"
            % (height - 92, n + 1, width, height, height - 140))
        objects.append(pdf_stream(text))
    objects.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
    return objects


def mixed_sizes_pdf():
    """Portrait, landscape, a double-width spread and portrait again: each kind keeps its shape."""
    sizes = [(612, 792), (612, 792), (792, 612), (1224, 792), (612, 792), (612, 792)]
    write_pdf(OUT / "pdf-mixed-sizes.pdf", sized_pdf(sizes),
              b"<< /Title (Mixed Sizes) >>")


def rotated_pdf():
    """Portrait pages turned a quarter by /Rotate 90, as a scanner stores a landscape page. The text
    is drawn turned back the other way, so on screen the pages are landscape and the words upright."""
    def content(n, width, height):
        # x' = 612 - y, y' = x: a line drawn left to right runs up the portrait page, which
        # /Rotate 90 turns clockwise to run left to right again, on a page 792 wide and 612 tall.
        return (b"q 0 1 -1 0 %d 0 cm\n" % width
                + b"BT /F1 28 Tf 72 520 Td (Sheet %d, turned upright) Tj ET\n" % (n + 1)
                + b"BT /F1 14 Tf 72 470 Td (The tide came in slowly over the flats and the boats lay still.) Tj ET\nQ")
    objects = sized_pdf([(612, 792)] * 3, page_extra=lambda n: b" /Rotate 90", content=content)
    # A link over sheet 1's title, to sheet 3, in the portrait page's own coordinates: the title runs
    # up from (612 - 520, 72), so its box is x 62 to 97, y 72 to 400.
    objects.append(b"<< /Type /Annot /Subtype /Link /Rect [62 72 97 400] /Border [0 0 0] /Dest [7 0 R /Fit] >>")
    objects[2] = objects[2][:-2] + b" /Annots [%d 0 R] >>" % len(objects)
    write_pdf(OUT / "pdf-rotated.pdf", objects, b"<< /Title (Turned Pages) >>")


def fixed_layout_book():
    """Six pages laid out by the book (rendition:layout pre-paginated), as a picture book or comic
    is, each 600 by 800 with a line of words near its top."""
    chapters = []
    for n in range(1, 7):
        body = (f'<p style="position:absolute;left:40px;top:60px;margin:0;font:24px serif">'
                f"Page {n}. The tide came in slowly over the flats.</p>")
        content = xhtml(f"Page {n}", body, '<meta name="viewport" content="width=600, height=800"/>')
        chapters.append(Chapter(f"p{n}", f"Page {n}", content))
    write_epub("fixed-layout.epub", "Fixed Layout Book", chapters, layout="pre-paginated")


def tall_pdf():
    """Pages far taller than they're wide, as a receipt or a long strip is: at fit width in a wide
    window they're drawn more than four times the size that fits."""
    write_pdf(OUT / "pdf-tall.pdf", sized_pdf([(150, 1200)] * 4), b"<< /Title (Tall Strips) >>")


def rtl_pdf():
    """A PDF whose XMP metadata says it's in Arabic, which foliate makes each page's document
    right to left from. The pages are still drawn whole, from their left edge."""
    objects = sized_pdf([(612, 792)] * 2)
    xmp = (b'<?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?><x:xmpmeta xmlns:x="adobe:ns:meta/">'
           b'<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" '
           b'xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:language><rdf:Bag><rdf:li>ar</rdf:li></rdf:Bag>'
           b'</dc:language></rdf:Description></rdf:RDF></x:xmpmeta><?xpacket end="w"?>')
    objects.append(pdf_stream(xmp, b"/Type /Metadata /Subtype /XML "))
    objects[0] = b"<< /Type /Catalog /Pages 2 0 R /Metadata %d 0 R >>" % len(objects)
    write_pdf(OUT / "pdf-rtl.pdf", objects, b"<< /Title (Right to Left) >>")


def user_unit_pdf():
    """A page that measures itself in units of two points (/UserUnit 2), as large drawings do: half
    a letter page's numbers, shown at a letter page's size."""
    objects = sized_pdf([(306, 396)], page_extra=lambda n: b" /UserUnit 2", content=lambda n, width, height: (
        b"BT /F1 14 Tf 36 340 Td (Sheet 1, in units of two) Tj ET\n"
        b"BT /F1 7 Tf 36 300 Td (The tide came in slowly over the flats.) Tj ET"))
    write_pdf(OUT / "pdf-user-unit.pdf", objects, b"<< /Title (Big Units) >>")


def forms_pdf():
    """A page with a filled-in text field and a ticked box (AcroForm), which Readme shows as drawn
    and never lets be typed into: it doesn't write into PDFs."""
    objects = sized_pdf([(612, 792)])
    font = len(objects)
    text_ap = pdf_stream(b"/Tx BMC q BT 0 0 0 rg /F1 18 Tf 4 8 Td (Ada Mariner) Tj ET Q EMC",
                         b"/Type /XObject /Subtype /Form /BBox [0 0 300 30] /Resources << /Font << /F1 %d 0 R >> >> " % font)
    objects.append(text_ap)
    text_ap_number = len(objects)
    tick_ap = pdf_stream(b"q 0 0 0 rg 3 3 14 14 re f Q", b"/Type /XObject /Subtype /Form /BBox [0 0 20 20] ")
    objects.append(tick_ap)
    tick_number = len(objects)
    objects.append(b"<< /Type /Annot /Subtype /Widget /FT /Tx /T (name) /V (Ada Mariner) /Rect [72 560 372 590] "
                   b"/F 4 /P 3 0 R /DA (/F1 18 Tf 0 g) /AP << /N %d 0 R >> >>" % text_ap_number)
    field = len(objects)
    objects.append(b"<< /Type /Annot /Subtype /Widget /FT /Btn /T (paid) /V /Yes /AS /Yes /Rect [72 520 92 540] "
                   b"/F 4 /P 3 0 R /AP << /N << /Yes %d 0 R >> >> >>" % tick_number)
    box = len(objects)
    objects[2] = objects[2][:-2] + b" /Annots [%d 0 R %d 0 R] >>" % (field, box)
    objects[0] = (b"<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [%d 0 R %d 0 R] "
                  b"/DA (/F1 12 Tf 0 g) /DR << /Font << /F1 %d 0 R >> >> >> >>" % (field, box, font))
    write_pdf(OUT / "pdf-forms.pdf", objects, b"<< /Title (Harbour Form) >>")


def actions_pdf():
    """Three pages whose first has the links LaTeX beamer and many forms add: a Next Page button (a
    named action, which Readme doesn't follow), a link to page 3 given by its number rather than its
    page object, and one to a named destination that isn't there. The outline's one entry also names
    page 3 by number. The page must still be drawn, and the numbered links lead to page 3."""
    objects = book_pdf_objects(3, b"Page Buttons")
    links = [
        (b"[72 640 300 680]", b"/A << /S /Named /N /NextPage >>"),
        (b"[72 590 300 620]", b"/Dest [2 /Fit]"),
        (b"[72 540 300 570]", b"/Dest (nowhere)"),
    ]
    numbers = []
    for rect, action in links:
        objects.append(b"<< /Type /Annot /Subtype /Link /Rect %s /Border [0 0 0] %s >>" % (rect, action))
        numbers.append(b"%d 0 R" % len(objects))
    objects[2] = objects[2][:-2] + b" /Annots [%s] >>" % b" ".join(numbers)
    root = len(objects) + 1
    objects.append(b"<< /Type /Outlines /First %d 0 R /Last %d 0 R /Count 1 >>" % (root + 1, root + 1))
    objects.append(b"<< /Title (Third Sheet) /Parent %d 0 R /Dest [2 /Fit] >>" % root)
    objects[0] = b"<< /Type /Catalog /Pages 2 0 R /Outlines %d 0 R >>" % root
    write_pdf(OUT / "pdf-actions.pdf", objects, b"<< /Title (Page Buttons) >>")


def aes(key, data, mode="cbc", iv=b"\x00" * 16, pad=False):
    """AES through the openssl command line (no Python crypto library is needed for the fixtures)."""
    import subprocess

    bits = len(key) * 8
    command = ["openssl", "enc", "-aes-%d-%s" % (bits, mode), "-K", key.hex()]
    if mode == "cbc":
        command += ["-iv", iv.hex()]
    if not pad:
        command.append("-nopad")
    return subprocess.run(command, input=data, capture_output=True, check=True).stdout


def r6_hash(password, salt, user_data=b""):
    """Algorithm 2.B of ISO 32000-2 (7.6.4.3.4): the hash of a revision 6 password."""
    import hashlib

    k = hashlib.sha256(password + salt + user_data).digest()
    round_number = 0
    while True:
        e = aes(k[:16], (password + k + user_data) * 64, iv=k[16:32])
        k = [hashlib.sha256, hashlib.sha384, hashlib.sha512][sum(e[:16]) % 3](e).digest()
        round_number += 1
        if round_number >= 64 and e[-1] <= round_number - 32:
            return k[:32]


def aes_password_pdf():
    """A user password with AES-256 (standard handler, revision 6), as qpdf and Acrobat write it now.

    Salts and the file key are fixed, so the file is the same on every run. Its streams and strings
    are really encrypted, so it opens with the password in another reader."""
    import hashlib
    import random as random_module

    rng = random_module.Random(61)
    file_key = rng.randbytes(32)
    user, owner = b"secret", b"owner"
    user_salts, owner_salts = rng.randbytes(16), rng.randbytes(16)
    u = r6_hash(user, user_salts[:8]) + user_salts
    ue = aes(r6_hash(user, user_salts[8:]), file_key)
    o = r6_hash(owner, owner_salts[:8], u) + owner_salts
    oe = aes(r6_hash(owner, owner_salts[8:], u), file_key)
    permissions = -4
    perms = aes(file_key, struct.pack("<i", permissions) + b"\xff\xff\xff\xffTadb" + rng.randbytes(4), mode="ecb")

    def encrypt(data):
        iv = hashlib.md5(data).digest()
        return iv + aes(file_key, data, iv=iv, pad=True)

    objects = book_pdf_objects(2, b"Locked Tight")
    for number in (4, 6):
        plain = objects[number - 1].split(b"stream\n", 1)[1].rsplit(b"\nendstream", 1)[0]
        objects[number - 1] = pdf_stream(encrypt(plain))
    objects.append(b"<< /Filter /Standard /V 5 /R 6 /Length 256 /CF << /StdCF << /AuthEvent /DocOpen /CFM /AESV3 "
                   b"/Length 32 >> >> /StmF /StdCF /StrF /StdCF /O <%s> /U <%s> /OE <%s> /UE <%s> /P %d /Perms <%s> >>"
                   % tuple(part.hex().encode() if isinstance(part, bytes) else part
                           for part in (o, u, oe, ue, permissions, perms)))
    encrypt_number = len(objects)
    file_id = hashlib.md5(b"pdf-password-aes.pdf").hexdigest().encode()
    info = b"<< /Title <%s> /Author <%s> >>" % (encrypt(b"Locked Tight").hex().encode(), encrypt(b"Ada Mariner").hex().encode())
    write_pdf(OUT / "pdf-password-aes.pdf", objects, info, b" /Encrypt %d 0 R /ID [<%s> <%s>]" % (encrypt_number, file_id, file_id))


def broken_pdfs():
    """Damaged PDFs, which must never hang the import or the reader: the 12-page book cut off halfway,
    with no cross-reference table or trailer, and a PDF header followed by junk."""
    whole = (OUT / "pdf-book.pdf").read_bytes()
    (OUT / "pdf-truncated.pdf").write_bytes(whole[: len(whole) // 2])
    (OUT / "pdf-garbage.pdf").write_bytes(b"%PDF-1.7\n" + random.Random(62).randbytes(64 * 1024))
    # Four pages, the last of which isn't a page at all: the reader shows "This page could not be
    # displayed" there, and the other three as usual. (A lost page in the middle makes PDF.js count
    # the pages only up to it.)
    objects = book_pdf_objects(4, b"Lost Page")
    objects[8] = b"null"
    write_pdf(OUT / "pdf-lost-page.pdf", objects, b"<< /Title (Lost Page) >>")


def measure_text_pdf(path, pages, rng):
    """A long text PDF: 40 lines of Times on each page."""
    contents = []
    for n in range(pages):
        lines = [b"BT /F1 18 Tf 72 740 Td (Page %d) Tj ET" % (n + 1)]
        for row in range(40):
            words = " ".join(rng.choice(WORDS) for _ in range(12)).encode()
            lines.append(b"BT /F2 11 Tf 72 %d Td (%s) Tj ET" % (710 - 16 * row, words))
        contents.append(b"\n".join(lines))
    font = first_after_pages(pages)
    objects = pdf_pages(contents, b"<< /Font << /F1 %d 0 R /F2 %d 0 R >> >>" % (font, font + 1))
    objects.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
    objects.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Times-Roman /Encoding /WinAnsiEncoding >>")
    write_pdf(path, objects, b"<< /Title (Measure Text) >>")


def measure_scan_pdf(path, target_bytes, rng, work):
    """Full-page JPEG scans of noise, which JPEG can't shrink, until the file is about target_bytes.

    Each page has its own copy of the image, as a real scan would. sips makes the JPEG.
    """
    import subprocess

    width, height = 1700, 2200  # US Letter at 200 dpi
    rows = b"".join(b"\x00" + rng.randbytes(width * 3) for _ in range(height))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    png_path, jpeg_path = work / "noise.png", work / "noise.jpg"
    png_path.write_bytes(
        b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(rows, 1)) + chunk(b"IEND", b"")
    )
    subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "80", str(png_path), "--out", str(jpeg_path)],
                   check=True, capture_output=True)
    jpeg = jpeg_path.read_bytes()
    pages = max(1, target_bytes // len(jpeg))
    image = first_after_pages(pages)
    objects = pdf_pages(
        [b"q 612 0 0 792 0 0 cm /Im0 Do Q"] * pages,
        [b"<< /XObject << /Im0 %d 0 R >> >>" % (image + i) for i in range(pages)],
    )
    for _ in range(pages):
        objects.append(pdf_stream(jpeg, b"/Type /XObject /Subtype /Image /Width %d /Height %d "
                                        b"/ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode " % (width, height)))
    write_pdf(path, objects, b"<< /Title (Measure Scan) >>")


def measure(folder):
    folder.mkdir(parents=True, exist_ok=True)
    measure_text_pdf(folder / "text-300.pdf", 300, random.Random(11))
    # Phase 4: 500 turns through it stay inside the budgets.
    measure_text_pdf(folder / "text-2000.pdf", 2000, random.Random(13))
    measure_scan_pdf(folder / "scan-100mb.pdf", 100 * 1024 * 1024, random.Random(12), folder)
    for name in ("noise.png", "noise.jpg"):
        (folder / name).unlink()


def main():
    import sys

    if len(sys.argv) == 3 and sys.argv[1] == "--measure":
        measure(Path(sys.argv[2]).resolve())
        return
    OUT.mkdir(parents=True, exist_ok=True)
    spreads_book()
    late_resources_book()
    long_book()
    search_book()
    big_chapter_book()
    write_epub("no-cover.epub", "No Cover Book", short_chapters(random.Random(4)))
    broken_chapter_book()
    write_epub("no-toc.epub", "No TOC Book", short_chapters(random.Random(5)), has_toc=False)
    scripted_book()
    remote_image_book()
    link_hints_book()
    drm_book()
    obfuscated_book()
    locked_books()
    comment_book()
    plain_zip()
    wide_content_book()
    (OUT / "not-an-epub.epub").write_bytes(random.Random(6).randbytes(4096))
    # Phase 0 spike: PDF.js inside the web view. Phase 6 replaces these with the full PDF set.
    text_pdf("spike-text.pdf", 3)
    cjk_pdf()
    jpx_pdf()
    import_pdfs()
    reading_pdfs()
    poster_pdf()
    scan_pdfs()
    astral_pdf()
    dense_pdf()
    # Phase 6: the rest of the PDF set.
    mixed_sizes_pdf()
    rotated_pdf()
    forms_pdf()
    rtl_pdf()
    fixed_layout_book()
    tall_pdf()
    user_unit_pdf()
    actions_pdf()
    aes_password_pdf()
    broken_pdfs()


if __name__ == "__main__":
    main()
