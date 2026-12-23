#!/usr/bin/env python3
"""Rebuilds the website files that machines read, from the pages themselves.

  scripts/website-meta.py      run it after every change to a page in website/, and at a release

Writes website/sitemap.xml, robots.txt, llms.txt and llms-full.txt, and the JSON-LD block in the
English and the Dutch homepage (SoftwareApplication and FAQPage) and in /faq/ and /nl/faq/ (FAQPage
only), each in its own language. The version and the download link come from the homepage, the
questions from each page's FAQ, and titles and descriptions from each page, so none of them is kept
twice. Stops when a page misses its title, description, h1 or right canonical, or when / and /nl/
differ in version or download.
"""
import html, json, re, sys
from html.parser import HTMLParser
from pathlib import Path

SITE = Path(__file__).resolve().parent.parent / "website"
BASE = "https://transcribe.wavesweb.nl/"
REPO = "https://github.com/loneborz/wavesweb-transcribe"
NAME = "Wavesweb Transcribe"
# The one-liners of BRAND.md. Change them there first.
ONE_LINER = "Local, privacy-first speech-to-text for macOS. Everything stays on your device."
ONE_LINER_NL = "Lokale, privacy-first spraak-naar-tekst voor macOS. Alles blijft op je eigen apparaat."
# The homepages: the words of their JSON-LD that are not on the page itself.
HOMES = {
    "": {"lang": "en", "description": ONE_LINER, "system": "macOS 26 or later"},
    "nl/": {"lang": "nl", "description": ONE_LINER_NL, "system": "macOS 26 of nieuwer"},
}

FAQS = {"faq/": "en", "nl/faq/": "nl"}  # the pages with every question, and their language

SECTIONS = ["", "nl/", "nl/toepassingen/", "nl/modellen/", "nl/faq/", "use-cases/", "models/", "faq/", "journal/", "privacy/"]  # the order in the sitemap and in llms-full.txt
MODELS = ["cohere-transcribe-2", "whisper", "apple-speech"]  # the order of the cards on /models/


def clean(text):
    return re.sub(r"\s+", " ", html.unescape(text)).strip()


def one(pattern, source, what, path):
    found = re.findall(pattern, source, re.S)
    if len(found) != 1:
        sys.exit(f"website/{path}index.html: {len(found)} x {what}, expected 1")
    return clean(re.sub(r"<[^>]+>", "", found[0]))


class Markdown(HTMLParser):
    """The words of <main> as Markdown. Leaves out pictures, demos and navigation."""

    SKIP_TAGS = {"svg", "script", "style", "figure", "fieldset", "nav", "audio"}
    SKIP_CLASSES = {"pane", "actions", "back", "close", "kind"}
    VOID = {"img", "br", "input", "hr", "meta", "link"}
    HEADINGS = {"h1": "## ", "h2": "### ", "summary": "#### ", "h3": "#### "}
    BLOCKS = {"p", "div", "li", "ul", "ol", "dl", "section", "article", "button", "details", "pre", *HEADINGS}

    def __init__(self, url):
        super().__init__()
        self.url, self.out, self.text = url, [], ""
        self.stack, self.in_main, self.bullet, self.pre = [], False, False, False
        self.link = None

    def flush(self, prefix=""):
        text = self.text.strip("\n") if self.pre else clean(self.text)
        self.text = ""
        if not text:
            return
        if self.pre:
            text = f"```\n{text}\n```"
        elif not prefix and self.bullet:
            prefix = "- "
        self.bullet = False
        tight = prefix == "- " and self.out and self.out[-1].startswith("- ")
        if self.out and not tight:
            self.out.append("")
        self.out.append(prefix + text)

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if tag == "main":
            self.in_main = True
        if not self.in_main:
            return
        classes = set((a.get("class") or "").split())
        skipped = bool(self.stack and self.stack[-1][1])
        skip = (skipped or tag in self.SKIP_TAGS or bool(classes & self.SKIP_CLASSES)
                or a.get("aria-hidden") == "true" or a.get("role") == "img")
        if tag in self.VOID:
            if tag == "br" and not skip:
                self.text += " "
            return
        inline = tag == "button" and "term" in classes
        self.stack.append((tag, skip, inline, classes))
        if skip:
            return
        if tag in self.BLOCKS and not inline:
            self.flush()
        if tag == "li" or (tag == "div" and self.stack[-2][0] == "dl"):
            self.bullet = True
        if tag == "pre":
            self.pre = True
        if tag == "a" and a.get("href"):
            self.link = (len(self.text), a["href"])
        if tag in ("strong", "b"):
            self.text += "**"
        if tag == "code" and not self.pre:
            self.text += "`"

    def handle_endtag(self, tag):
        if tag == "main":
            self.flush()
            self.in_main = False
        if not self.in_main or tag in self.VOID:
            return
        opened, skip, inline, classes = self.stack.pop()
        if opened != tag:
            sys.exit(f"{self.url}: </{tag}> closes <{opened}>")
        if skip:
            return
        if tag in ("strong", "b"):
            self.text += "**"
        if tag == "code" and not self.pre:
            self.text += "`"
        if tag == "dt" or "walk-name" in classes:
            self.text = self.text.rstrip() + ": "
        if tag == "a" and self.link:
            start, href = self.link
            self.link = None
            if self.text[start:].strip():
                href = BASE + href.lstrip("/") if href.startswith("/") else self.url + href if href.startswith("#") else href
                self.text = f"{self.text[:start]}[{clean(self.text[start:])}]({href})"
        if tag in self.BLOCKS and not inline:
            self.flush(self.HEADINGS.get(tag, ""))
        if tag == "pre":
            self.pre = False

    def handle_data(self, data):
        if self.in_main and not (self.stack and self.stack[-1][1]):
            self.text += data


def read(path):
    source = (SITE / path / "index.html").read_text()
    url = BASE + path
    if one(r'<link rel="canonical" href="([^"]*)">', source, "canonical", path) != url:
        sys.exit(f"website/{path}index.html: the canonical is not {url}")
    body = Markdown(url)
    body.feed(re.sub(r"<!--.*?-->", "", source, flags=re.S))
    return {
        "path": path, "url": url, "source": source,
        "title": one(r"<title>(.*?)</title>", source, "title", path),
        "description": one(r'<meta name="description" content="([^"]*)">', source, "description", path),
        "h1": one(r"<h1[^>]*>(.*?)</h1>", source, "h1", path).rstrip("."),
        "text": "\n".join(body.out).strip(),
    }


def order(path):
    section = next(i for i in range(len(SECTIONS) - 1, -1, -1) if path.startswith(SECTIONS[i]))
    version = re.fullmatch(r"journal/(\d+)\.(\d+)\.(\d+)/", path)
    rank = [-int(n) for n in version.groups()] if version else [MODELS.index(m) for m in MODELS if path == f"models/{m}/"]
    # In a section: its overview, then its pages, then the releases, newest first.
    return section, path != SECTIONS[section], bool(version), rank, path


def faq_ld(page, lang):
    questions = re.findall(r"<details>\s*<summary>(.*?)</summary>\s*<p>(.*?)</p>\s*</details>", page["source"], re.S)
    if not questions or len(questions) != page["source"].count("<details"):
        sys.exit(f"website/{page['path']}index.html: a question in the FAQ has another form than <summary> and one <p>")
    return {
        "@type": "FAQPage",
        "@id": page["url"] + "#questions",
        "inLanguage": lang,
        "mainEntity": [
            {"@type": "Question", "name": clean(q), "acceptedAnswer": {"@type": "Answer", "text": clean(re.sub(r"<[^>]+>", "", a))}}
            for q, a in questions
        ],
    }


def app_ld(home, version, dmg):
    words = HOMES[home["path"]]
    return {
        "@type": "SoftwareApplication",
        "@id": home["url"] + "#app",
        "name": NAME,
        "description": words["description"],
        "url": home["url"],
        "image": BASE + "share.png",
        "applicationCategory": "UtilitiesApplication",
        "operatingSystem": words["system"],
        "processorRequirements": "Apple silicon",
        "softwareVersion": version,
        "downloadUrl": dmg,
        "releaseNotes": f"{BASE}journal/{version}/",
        "license": REPO + "/blob/main/LICENSE",
        "isAccessibleForFree": True,
        "offers": {"@type": "Offer", "price": "0", "priceCurrency": "EUR"},
        "publisher": {"@type": "Organization", "name": "Wavesweb", "url": "https://wavesweb.nl/"},
        "sameAs": REPO,
    }


def write_ld(page, graph):
    data = json.dumps({"@context": "https://schema.org", "@graph": graph}, ensure_ascii=False, indent=1)
    block = '<script type="application/ld+json">\n' + data.replace("</", "<\\/") + "\n</script>"
    source = re.sub(r'<script type="application/ld\+json">.*?</script>\n', "", page["source"], flags=re.S)
    (SITE / page["path"] / "index.html").write_text(source.replace("</head>", block + "\n</head>", 1))


def main():
    pages = sorted((read(str(f.parent.relative_to(SITE)).strip(".") + ("/" if f.parent != SITE else ""))
                    for f in SITE.rglob("index.html")), key=lambda p: order(p["path"]))
    homes = [p for p in pages if p["path"] in HOMES]
    home = homes[0]
    version = one(r"<li>Version ([\d.]+)</li>", home["source"], "version", "")
    for p in homes:
        if one(r"<li>Versi(?:on|e) ([\d.]+)</li>", p["source"], "version", p["path"]) != version:
            sys.exit(f"website/{p['path']}index.html: the version is not {version}, as on the homepage")
        links = set(re.findall(r'href="([^"]+\.dmg)"', p["source"]))
        if len(links) != 1 or f"v{version}/" not in (dmg := links.pop()):
            sys.exit(f"website/{p['path']}index.html: the download links do not all point to {version}")
    if not (SITE / "journal" / version / "index.html").exists():
        sys.exit(f"website/journal/{version}/ does not exist")

    for p in homes:
        write_ld(p, [app_ld(p, version, dmg), faq_ld(p, HOMES[p["path"]]["lang"])])
    for p in pages:
        if p["path"] in FAQS:
            write_ld(p, [faq_ld(p, FAQS[p["path"]])])

    urls = "\n".join(f"  <url><loc>{p['url']}</loc></url>" for p in pages)
    (SITE / "sitemap.xml").write_text('<?xml version="1.0" encoding="UTF-8"?>\n'
                                      f'<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n{urls}\n</urlset>\n')
    (SITE / "robots.txt").write_text(f"User-agent: *\nAllow: /\n\nSitemap: {BASE}sitemap.xml\n")

    # Facts of the released app: doc-4, claims table.
    intro = f"""# {NAME}

> {ONE_LINER}

{NAME} is local transcription for Mac: a native app that turns recordings, calls and media files into timestamped text.

- Records the microphone, the audio of one app, or both together. Transcribes M4A, MP3, WAV, MP4 and MOV files. It does not take links.
- Speech models that run on the Mac: Cohere Transcribe 2 in two sizes, 2B and 450M Nano (recommended for accuracy, especially in Dutch and in long conversations), Whisper Large V3 Turbo (all 17 languages) and Apple Speech (the built-in default, with no model to download).
- 17 languages, one chosen per file. Whisper supports all 17, Cohere 14 (not Russian, Swedish or Turkish), Apple Speech the ones macOS offers.
- Audio and text are never uploaded, and there is no account. The app goes online only to download a speech model on request; macOS manages Apple's language files.
- Every transcript is a Markdown file in a folder the user chooses, without a database. Bookmarks, notes and search in the open transcript are built in.
- It does not label speakers, summarize, or edit the transcript.
- Version {version}. Needs macOS 26 or later on Apple silicon. The current version is a free download, a notarized DMG. Open source (MIT).
"""
    def links_to(chosen):
        return "\n".join(f"- [{p['h1']}]({p['url']}): {p['description']}" for p in chosen)

    releases = [p for p in pages if re.search(r"/[\d.]+/$", p["path"])]
    rest = [p for p in pages if p not in releases]
    for p in releases:
        p["h1"] = f"{p['path'].split('/')[1]}: {p['h1']}"
    for p in homes:   # their h1 is the hero line, not a name
        p["h1"] = NAME if p is home else f"{NAME} in Dutch (Nederlands)"
    for p in rest:
        if p["path"].startswith("nl/") and p not in homes:
            p["h1"] += " (Dutch)"
    (SITE / "llms.txt").write_text(f"""{intro}
## Pages

{links_to(rest)}

## Download and source

- [Download for Mac]({dmg}): version {version}, notarized DMG
- [Source code]({REPO}): GitHub, MIT License
- [Full text of this website]({BASE}llms-full.txt): every page in one file

## Optional

{links_to(releases)}
""")
    parts = [intro]
    for p in rest + releases:
        if p is releases[0]:
            parts.append("---\n\nThe release notes below describe each version at its own time. Later versions changed or removed some of it.\n")
        language = "\nLanguage: Dutch, the counterpart of the English page" if p["path"].startswith("nl/") else ""
        parts.append(f"---\n\nSource: {p['url']}{language}\n\n{p['text']}\n")
    (SITE / "llms-full.txt").write_text("\n".join(parts))
    print(f"{len(pages)} pages, version {version}")


main()
