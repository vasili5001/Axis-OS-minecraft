# -*- coding: utf-8 -*-
"""Reader-режим и веб-поиск Asksis Server: HTML -> безопасный Asksis Page JSON."""
import html as html_mod
import json
import re
import urllib.parse
import urllib.request

import config
import models
import security

try:  # опционально: beautifulsoup4 ставится из requirements.txt
    from bs4 import BeautifulSoup  # type: ignore
except Exception:  # pragma: no cover
    BeautifulSoup = None


def _clean_text(s):
    s = html_mod.unescape(str(s or ""))
    s = re.sub(r"[ \t\r\f\v]+", " ", s)
    s = re.sub(r"\n\s*\n+", "\n\n", s)
    return s.strip()


class _SimpleNode:
    def __init__(self, tag, attrs=None, parent=None):
        self.tag = tag
        self.attrs = dict(attrs or {})
        self.children = []
        self.parent = parent

    def get_text(self, sep=""):
        out = []
        for ch in self.children:
            if isinstance(ch, str):
                out.append(ch)
            elif ch.tag not in ("script", "style", "noscript"):
                out.append(ch.get_text(sep))
        return sep.join(x for x in out if x)


class _MiniHTMLParser:
    """Лёгкий fallback-парсер на html.parser (если bs4 не установлен)."""
    SKIP = {"script", "style", "noscript", "svg", "canvas", "template", "iframe"}
    VOID = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"}

    def __init__(self):
        self.root = _SimpleNode("document")
        self.stack = [self.root]
        from html.parser import HTMLParser
        outer = self

        class P(HTMLParser):
            def handle_starttag(self, tag, attrs):
                tag = tag.lower()
                node = _SimpleNode(tag, attrs, outer.stack[-1])
                outer.stack[-1].children.append(node)
                if tag not in outer.VOID and tag not in outer.SKIP:
                    outer.stack.append(node)

            def handle_startendtag(self, tag, attrs):
                tag = tag.lower()
                node = _SimpleNode(tag, attrs, outer.stack[-1])
                outer.stack[-1].children.append(node)

            def handle_endtag(self, tag):
                tag = tag.lower()
                for i in range(len(outer.stack) - 1, 0, -1):
                    if outer.stack[i].tag == tag:
                        del outer.stack[i:]
                        break

            def handle_data(self, data):
                if data:
                    outer.stack[-1].children.append(data)

        self.parser = P(convert_charrefs=True)

    def feed(self, html_text):
        self.parser.feed(html_text)
        return self.root


def _walk(node, out):
    out.append(node)
    for ch in getattr(node, "children", []) or []:
        if isinstance(ch, _SimpleNode):
            _walk(ch, out)


def parse_html_to_page(html_text, final_url, title_fallback="", max_blocks=80):
    """Преобразует HTML в Asksis Page JSON (безопасные декларативные блоки)."""
    blocks = []
    source_title = ""
    if BeautifulSoup is not None:
        soup = BeautifulSoup(html_text, "html.parser")
        for bad in soup(["script", "style", "noscript", "svg", "canvas", "iframe", "form", "nav", "footer", "header", "aside"]):
            bad.decompose()
        if soup.title and soup.title.string:
            source_title = _clean_text(soup.title.string)
        main = soup.find("article") or soup.find("main") or soup.body or soup

        def add_block(b):
            if len(blocks) < max_blocks:
                blocks.append(b)

        def handle(el):
            name = getattr(el, "name", None)
            if not name:
                return
            if el.find_parent(["nav", "footer", "header", "aside", "form", "script", "style"]) is not None:
                return
            if name in ("h1", "h2", "h3", "h4"):
                txt = _clean_text(el.get_text(" "))
                if txt:
                    add_block(models.heading(txt, 1 if name == "h1" else (2 if name in ("h2", "h3") else 3)))
            elif name == "p":
                txt = _clean_text(el.get_text(" "))
                if txt:
                    add_block(models.text_block(txt))
            elif name == "blockquote":
                txt = _clean_text(el.get_text("\n"))
                if txt:
                    add_block(models.quote(txt))
            elif name == "pre":
                txt = str(el.get_text("\n"))
                if txt.strip():
                    add_block(models.code_block(txt[:8000]))
            elif name in ("ul", "ol"):
                items = [_clean_text(li.get_text(" ")) for li in el.find_all("li", recursive=False)]
                items = [x for x in items if x]
                if items:
                    add_block(models.list_block(items, ordered=(name == "ol")))
            elif name == "a":
                href = el.get("href")
                label = _clean_text(el.get_text(" ")) or str(href or "")
                if href and len(label) > 1:
                    url = urllib.parse.urljoin(final_url, href)
                    if url.startswith(("http://", "https://")):
                        add_block(models.link_block(label[:160], url, ""))
            elif name == "img":
                alt = _clean_text(el.get("alt", "")) or "image"
                add_block(models.text_block("[IMG: %s]" % alt[:120], muted=True))

        for el in main.find_all(["h1", "h2", "h3", "h4", "p", "blockquote", "pre", "ul", "ol", "img", "a"]):
            handle(el)
            if len(blocks) >= max_blocks:
                break
    else:
        root = _MiniHTMLParser().feed(html_text)
        nodes = []
        _walk(root, nodes)
        for el in nodes:
            if getattr(el, "tag", "") == "title" and not source_title:
                source_title = _clean_text(el.get_text(""))
            if len(blocks) >= max_blocks:
                break
            t = el.tag
            if t in ("h1", "h2", "h3", "h4"):
                txt = _clean_text(el.get_text(" "))
                if txt:
                    blocks.append(models.heading(txt, 1 if t == "h1" else (2 if t in ("h2", "h3") else 3)))
            elif t == "p":
                txt = _clean_text(el.get_text(" "))
                if txt and len(txt) > 1:
                    blocks.append(models.text_block(txt))
            elif t == "blockquote":
                txt = _clean_text(el.get_text("\n"))
                if txt:
                    blocks.append(models.quote(txt))
            elif t == "pre":
                txt = el.get_text("\n")
                if txt.strip():
                    blocks.append(models.code_block(txt[:8000]))
            elif t == "ul" or t == "ol":
                items = [_clean_text(ch.get_text(" ")) for ch in el.children if isinstance(ch, _SimpleNode) and ch.tag == "li"]
                items = [x for x in items if x]
                if items:
                    blocks.append(models.list_block(items, ordered=(t == "ol")))
            elif t == "img":
                alt = _clean_text(el.attrs.get("alt", "")) or "image"
                blocks.append(models.text_block("[IMG: %s]" % alt[:120], muted=True))
            elif t == "a":
                href = el.attrs.get("href", "")
                label = _clean_text(el.get_text(" "))
                if href and label and len(label) > 1 and href.startswith(("http://", "https://")):
                    blocks.append(models.link_block(label[:160], href, ""))
    title = source_title or title_fallback or "Reader"
    if not blocks:
        blocks.append(models.text_block("На странице не найден основной текст. Откройте оригинал в браузере ПК.", muted=True))
    blocks.append(models.hr_block())
    blocks.append(models.row_block([
        {"label": "Перезагрузить", "action": "retry", "arg": ""},
        {"label": "Сохранить .txt", "action": "save_txt", "arg": ""},
        {"label": "Копировать URL", "action": "copy", "arg": final_url},
        {"label": "На главную", "action": "navigate", "arg": "axis://home"},
    ]))
    return models.make_page(title, final_url, "reader", blocks)


def reader_page(url):
    final_url, raw, ctype = security.safe_fetch(url)
    charset = "utf-8"
    m = re.search(r"charset=([\w-]+)", ctype or "", re.I)
    if m:
        charset = m.group(1)
    try:
        html_text = raw.decode(charset, errors="replace")
    except LookupError:
        html_text = raw.decode("utf-8", errors="replace")
    host = urllib.parse.urlsplit(final_url).hostname or "page"
    return parse_html_to_page(html_text, final_url, title_fallback=host)


def wikipedia_search(query, lang="ru", limit=8):
    """Прямой fallback поиска через Wikipedia OpenSearch API."""
    lang = "en" if str(lang).lower().startswith("en") else "ru"
    url = "https://%s.wikipedia.org/w/api.php?action=query&list=search&format=json&utf8=1&srlimit=%d&srsearch=%s" % (
        lang, max(1, min(15, int(limit))), urllib.parse.quote(query))
    req = urllib.request.Request(url, headers={"User-Agent": config.USER_AGENT, "Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=config.READER_TIMEOUT) as resp:
        data = json.loads(resp.read(512 * 1024).decode("utf-8", errors="replace"))
    results = []
    for it in (data.get("query", {}) or {}).get("search", []) or []:
        title = str(it.get("title", ""))
        snippet = re.sub(r"<[^>]+>", " ", str(it.get("snippet", "")))
        snippet = html_mod.unescape(re.sub(r"\s+", " ", snippet)).strip()
        results.append({"title": title, "url": "https://%s.wikipedia.org/wiki/%s" % (lang, urllib.parse.quote(title.replace(" ", "_"))),
                        "desc": snippet})
    return results


def search_page(query, lang="ru"):
    query = str(query or "").strip()
    blocks = []
    if not query:
        return models.make_page("Поиск", "axis://search", "reader", [models.text_block("Пустой запрос.", muted=True)])
    results = []
    if config.SEARCH_PROVIDER == "wikipedia":
        try:
            results = wikipedia_search(query, lang)
        except Exception:
            results = []
    for r in results:
        blocks.append(models.link_block(r["title"], r["url"], r.get("desc", "")))
    if not results:
        blocks.append(models.text_block("Ничего не найдено. Попробуйте Wikipedia напрямую (!w / !we).", muted=True))
    blocks.append(models.hr_block())
    blocks.append(models.row_block([
        {"label": "Wiki RU", "action": "navigate", "arg": "axis://wiki/search?q=%s&lang=ru" % urllib.parse.quote(query)},
        {"label": "Wiki EN", "action": "navigate", "arg": "axis://wiki/search?q=%s&lang=en" % urllib.parse.quote(query)},
    ]))
    return models.make_page("Поиск: " + query, "asksis://search?q=" + urllib.parse.quote(query), "reader", blocks)
