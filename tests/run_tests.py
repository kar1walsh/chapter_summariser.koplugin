"""Chapter Summariser test suite. Run before every release.

    pip install lupa          (once; provides LuaJIT, the Lua KOReader uses)
    python3 tests/run_tests.py
    python3 tests/run_tests.py --update   (accept the current results as the new baseline,
                                           only after reviewing every reported difference)

What it checks, using a fake KOReader, a fake book and a fake Gemini (no network, no quota):
  1. scenario  - 26 scripted steps through every feature; every message, screen,
                 Gemini prompt and saved record must match the saved baseline.
  2. lonesome  - current-chapter features on the real Lonesome Dove TOC layout.
  3. shapes    - chapter detection on common table-of-contents layouts.
  4. library   - chapter detection on 152 real EPUB table-of-contents layouts
                 (titles and levels only; book names replaced with numbers).
  5. fixes     - behaviour that must hold (not compared with a baseline).
Any difference from the baseline is printed. Nothing is changed unless --update is given.
"""
import hashlib, json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
PLUGIN = os.path.dirname(HERE)
EXPECTED = os.path.join(HERE, "expected")
UPDATE = "--update" in sys.argv

try:
    from lupa.luajit21 import LuaRuntime
except ImportError:
    sys.exit("Please install lupa first:  pip install lupa")


def runtime():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(f'package.path = "{PLUGIN}/?.lua;" .. package.path')
    g = lua.globals()
    g.HARNESS_LIB = os.path.join(HERE, "lib")
    g.HARNESS_DIR = os.path.join(HERE, "harness")
    g.PLUGIN_MAIN = os.path.join(PLUGIN, "main.lua")
    lua.execute(f'dofile("{HERE}/harness/stubs.lua")')
    return lua


def to_plain(lua, value):
    """Lua table -> sorted, JSON-friendly Python data."""
    conv = lua.eval('''function(t)
        local function clean(v)
            if type(v) == "function" then return "<fn>" end
            if type(v) ~= "table" then return v end
            local n = 0
            for _ in pairs(v) do n = n + 1 end
            if n > 0 and n == #v then
                local list = {}
                for i = 1, #v do list[i] = clean(v[i]) end
                return list
            end
            local keys, out = {}, {}
            for k in pairs(v) do keys[#keys + 1] = k end
            table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
            for _, k in ipairs(keys) do out[#out + 1] = { tostring(k), clean(v[k]) } end
            return out
        end
        return require("json").encode(clean(t))
    end''')
    return json.loads(conv(value))


def scrub(v):
    if isinstance(v, str):
        # Drop tracebacks and the folder the tests happen to run from.
        return re.sub(r"\S*?(tests/harness/\w+\.lua)", r"\1", v.split("stack traceback:")[0])
    if isinstance(v, list):
        return [scrub(x) for x in v]
    return v


def describe(event):
    d = dict(event) if isinstance(event, list) and event and isinstance(event[0], list) else event
    kind = d.get("kind") if isinstance(d, dict) else None
    data = d.get("data") if isinstance(d, dict) else None
    text = json.dumps(data, ensure_ascii=False)
    return f"{kind}: {text[:160]}"


def test_scenario():
    lua = runtime()
    lua.execute(f'dofile("{HERE}/harness/scenario.lua")')
    log = scrub(to_plain(lua, lua.globals().LOG))
    wifi = scrub(to_plain(lua, lua.globals().WIFI))
    events = [[describe(e), hashlib.sha256(json.dumps(e, ensure_ascii=False).encode()).hexdigest()[:16]] for e in log]
    events += [["wifi " + describe(e), hashlib.sha256(json.dumps(e, ensure_ascii=False).encode()).hexdigest()[:16]] for e in wifi]
    return events


def test_lonesome():
    lua = runtime()
    lua.execute(f'dofile("{HERE}/harness/lonesome_flow.lua")')
    return list(lua.globals().RESULTS.values())


def test_shapes():
    lua = runtime()
    lua.execute(f'dofile("{HERE}/harness/toc_shapes.lua")')
    return list(lua.globals().RESULT.values())


def test_library():
    lua = runtime()
    p = lua.eval('function() local P = dofile(PLUGIN_MAIN); return P:new{ ui = { menu = { registerToMainMenu = function() end } } } end')()
    books = json.load(open(os.path.join(HERE, "library", "library_tocs.json"), encoding="utf-8"))
    result = {}
    for name in sorted(books):
        toc = lua.table_from([lua.table_from({"title": e["title"], "depth": e["depth"],
                                              "xpointer": f"xp:{i}", "original_index": i + 1})
                              for i, e in enumerate(books[name]["toc"])])
        result[name] = [e.title for e in p.getStoryEntries(p, toc).values()]
    return result


def test_fixes():
    lua = runtime()
    lua.execute(f'dofile("{HERE}/harness/fixes.lua")')
    failures = list(lua.globals().FAILURES.values())
    print(f"  {'fixes':9} {'OK' if not failures else 'FAILED'}")
    for f in failures:
        print("     " + f)
    return not failures


def compare(name, actual):
    path = os.path.join(EXPECTED, name + ".json")
    if UPDATE or not os.path.exists(path):
        os.makedirs(EXPECTED, exist_ok=True)
        json.dump(actual, open(path, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
        print(f"  {name:9} baseline saved")
        return True
    expected = json.load(open(path, encoding="utf-8"))
    if expected == actual:
        print(f"  {name:9} OK")
        return True
    print(f"  {name:9} DIFFERENT from baseline:")
    if isinstance(actual, dict):
        for k in sorted(set(expected) | set(actual)):
            if expected.get(k) != actual.get(k):
                print(f"     {k}: {len(expected.get(k) or [])} -> {len(actual.get(k) or [])} chapters")
                print(f"        was: {(expected.get(k) or [])[:8]}")
                print(f"        now: {(actual.get(k) or [])[:8]}")
    else:
        for i in range(max(len(expected), len(actual))):
            e = expected[i] if i < len(expected) else None
            a = actual[i] if i < len(actual) else None
            if e != a:
                print(f"     step {i}: was {str(e)[:150]}\n             now {str(a)[:150]}")
    return False


if __name__ == "__main__":
    print("Chapter Summariser tests")
    ok = all([
        compare("scenario", test_scenario()),
        compare("lonesome", test_lonesome()),
        compare("shapes", test_shapes()),
        compare("library", test_library()),
        test_fixes(),
    ])
    print("ALL PASSED" if ok else "SOME TESTS DIFFER - review the output above")
    sys.exit(0 if ok else 1)
