# Tests

These files are for development only. They are not part of the plugin and are left out of the install zip.

Run before every release:

```
pip install lupa
python3 tests/run_tests.py
```

The tests use a fake KOReader, a fake book and a fake Gemini, so they need no device, network or API quota. They compare everything against saved results in `expected/`:

- **scenario**: 26 scripted steps through every feature. Every message, screen, Gemini prompt and saved record must match. It also checks the v2.1.0 Wi-Fi fix.
- **lonesome**: the current-chapter features on the real *Lonesome Dove* table of contents.
- **shapes**: chapter detection on common table-of-contents layouts.
- **library**: chapter detection on 152 real EPUB table-of-contents layouts (titles and levels only; book names replaced with numbers).

If a test reports a difference, check that each change is intended. Accept the new results with `python3 tests/run_tests.py --update` only after that.

To add more books to the library test: `python3 -I tests/library/add_books.py <folder with EPUBs>`, then run the tests and review the new entries.

`check_globals.js` (needs Node and `npm install luaparse`) reports any Lua name used without being defined, which catches mistakes when code is moved between files.
