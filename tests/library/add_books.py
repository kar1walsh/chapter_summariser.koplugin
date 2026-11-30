"""Add EPUB table-of-contents layouts to the library test.

Usage: python3 -I tests/library/add_books.py <folder with EPUBs>

Only titles and nesting levels are read; no book text is stored, and book
names are replaced with numbers (book-153, book-154, ...). Layouts already in
the test are skipped. Afterwards run tests/run_tests.py, review the new books
in the output, and accept them with --update.
"""
import sys, os, json, zipfile, posixpath, re
import xml.etree.ElementTree as ET

def local(tag):
    return tag.rsplit('}', 1)[-1]

def read_xml(z, name):
    return ET.fromstring(z.read(name))

def opf_path(z):
    root = read_xml(z, "META-INF/container.xml")
    for el in root.iter():
        if local(el.tag) == "rootfile":
            return el.get("full-path")

def ncx_entries(root):
    out = []
    def walk(el, depth):
        for child in el:
            if local(child.tag) == "navPoint":
                label = ""
                for t in child.iter():
                    if local(t.tag) == "text":
                        label = (t.text or "").strip(); break
                out.append({"title": label, "depth": depth})
                walk(child, depth + 1)
    for el in root.iter():
        if local(el.tag) == "navMap":
            walk(el, 1); break
    return out

def nav_entries(root):
    out = []
    def walk(ol, depth):
        for li in ol:
            if local(li.tag) != "li":
                continue
            label = ""
            for c in li:
                if local(c.tag) in ("a", "span"):
                    label = " ".join("".join(c.itertext()).split()); break
            out.append({"title": label, "depth": depth})
            for c in li:
                if local(c.tag) == "ol":
                    walk(c, depth + 1)
    for el in root.iter():
        if local(el.tag) == "nav" and any(v == "toc" for k, v in el.attrib.items() if k.endswith("type")):
            for c in el:
                if local(c.tag) == "ol":
                    walk(c, 1); return out
    return out

def toc_for(path):
    z = zipfile.ZipFile(path)
    opf = opf_path(z)
    base = posixpath.dirname(opf)
    root = read_xml(z, opf)
    manifest = {}
    for el in root.iter():
        if local(el.tag) == "item":
            manifest[el.get("id")] = el
    ncx = None
    for el in root.iter():
        if local(el.tag) == "spine" and el.get("toc") in manifest:
            ncx = manifest[el.get("toc")].get("href")
    if not ncx:
        for item in manifest.values():
            if (item.get("media-type") or "") == "application/x-dtbncx+xml":
                ncx = item.get("href")
    # KOReader/crengine prefers the NCX when present, otherwise the EPUB3 nav.
    if ncx:
        entries = ncx_entries(read_xml(z, posixpath.normpath(posixpath.join(base, ncx))))
        if entries:
            return entries, "ncx"
    for item in manifest.values():
        if "nav" in (item.get("properties") or "").split():
            return nav_entries(read_xml(z, posixpath.normpath(posixpath.join(base, item.get("href"))))), "nav"
    return [], "none"

if __name__ == "__main__":
    here = os.path.dirname(os.path.abspath(__file__))
    store = os.path.join(here, "library_tocs.json")
    data = json.load(open(store, encoding="utf-8"))
    known = {json.dumps(v["toc"], sort_keys=True) for v in data.values()}
    next_id = max(int(k.split("-")[1]) for k in data) + 1 if data else 1
    added = 0
    for dirpath, _, files in os.walk(sys.argv[1]):
        for f in sorted(files):
            if not f.lower().endswith(".epub"):
                continue
            try:
                entries, source = toc_for(os.path.join(dirpath, f))
            except Exception as e:
                print("  skipped (could not read):", f, "-", str(e)[:80]); continue
            key = json.dumps(entries, sort_keys=True)
            if not entries or key in known:
                continue
            data[f"book-{next_id:03d}"] = {"toc": entries}
            known.add(key); next_id += 1; added += 1
    json.dump(data, open(store, "w", encoding="utf-8"), ensure_ascii=False, indent=0)
    print(added, "new layouts added;", len(data), "in total")
