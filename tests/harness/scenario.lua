-- Drive the plugin through every feature and record what happens.
-- Run identically against v2.0.0 and the new version; the logs must match.
os.time = function() return 1700000000 end
local json = require("json")

-- Build a deterministic fake book.
local parts, toc_spec = {}, {}
local cursor = 0
local function add(title, body, depth)
    toc_spec[#toc_spec + 1] = { title = title, off = cursor, depth = depth }
    parts[#parts + 1] = body
    cursor = cursor + #body
end
local function prose(tag, paragraphs)
    local out = {}
    for i = 1, paragraphs do
        out[#out + 1] = tag .. " paragraph " .. i .. ": Alice met Bob near the old mill and they talked about the missing key. "
            .. "She suspected Carol, though nobody knew for sure.\n\n"
    end
    return table.concat(out)
end
add("Cover", "COVER\n\n")
add("Foreword", prose("Foreword", 14000)) -- about 2 MB: forces the long-chapter path
for c = 1, 5 do add("Chapter " .. c, prose("Chapter " .. c, 12)) end
add("Acknowledgements", "Thanks to everyone.\n\n")
local doc = makeDoc(table.concat(parts), toc_spec)
local function chapterStart(title)
    for _, t in ipairs(toc_spec) do if t.title == title then return t.off end end
end

-- Fake Gemini answers.
local function defaultGemini(prompt, n)
    if prompt:find("chronological story-memory and chapter-recap engine", 1, true) then
        local data = json.decode(prompt:match("INPUT DATA %(JSON%):\n(.*)$"))
        local updates, target = {}, json.null and nil
        for _, u in ipairs(data.source_units) do
            updates[#updates + 1] = { unit_id = u.unit_id,
                memory_update = "Memory of " .. u.source_text:sub(1, 30),
                quick_note = (u.section_index == u.section_count) and ("Quick note: " .. u.source_text:sub(1, 20)) or nil }
            if u.final_section_of_target then target = "TARGET RECAP **bold** of " .. u.source_text:sub(1, 25) end
        end
        return json.encode({ memory_updates = updates, target_summary = target or "null-ish" }), nil, { partial = false }
    end
    local first = prompt:match("BEGINS\n(.-)\n") or prompt:sub(1, 40)
    return "# Heading\nRecap " .. n .. ": " .. first:sub(1, 40), nil, { partial = false }
end
CONFIG.gemini = defaultGemini

local Plugin = dofile(PLUGIN_MAIN)
local p = Plugin:new{ ui = { document = doc, doc_props = { display_title = "Test Book", language = "en" },
                             menu = { registerToMainMenu = function() end } } }
local function step(name) LOG[#LOG + 1] = { kind = "STEP", data = name } end
local function lastShown(kind)
    for i = #SHOWN, 1, -1 do if SHOWN[i].kind == kind then return SHOWN[i] end end
end
local function tap(kind, label)
    local w = lastShown(kind)
    for _, it in ipairs(w.item_table) do
        if it.text == label or (it.text and it.text:find(label, 1, true)) then return it.callback() end
    end
    error("no item " .. label)
end
local function confirm(ok)
    local w = lastShown("ConfirmBox")
    log_choice = ok and "ok" or "cancel"
    LOG[#LOG + 1] = { kind = "confirm", data = { text = w.text, ok_text = w.ok_text, choice = log_choice } }
    if ok then return w.ok_callback() end
    if w.cancel_callback then return w.cancel_callback() end
end
local function at(title, extra) doc.pos = chapterStart(title) + (extra or 0) end

local function settings(label, choice)
    local menu = {}; p:addToMainMenu(menu)
    local function find(list, text)
        for _, it in ipairs(list) do if it.text:find(text, 1, true) then return it end end
        error("no setting " .. text)
    end
    local found = find(find(menu.chapter_summariser.sub_item_table_func(), "Settings").sub_item_table, label)
    return choice and find(found.sub_item_table, choice) or found
end

step("main menu")
local items = {}; p:addToMainMenu(items)
for _, it in ipairs(items.chapter_summariser.sub_item_table_func()) do LOG[#LOG + 1] = { kind = "menuitem", data = it.text } end

step("no api key"); at("Chapter 3", 700); p:onChapterSummariserThisChapterSoFar()
step("save api key"); CONFIG.input_text = "  KEY123  "; settings("API Key").callback()
lastShown("InputDialog").buttons[1][2].callback()
step("length extended"); settings("Detailed Summary Length", "Extended").callback()
step("length standard"); settings("Detailed Summary Length", "Standard").callback()

step("picker, Chapter 3 (backfills 1-2)"); at("Chapter 3", 700); p:onChapterSummariserChooseChapter(); tap("Menu", "Chapter 3")
step("picker again, saved"); p:onChapterSummariserChooseChapter(); tap("Menu", "Chapter 3"); tap("Menu", "View Saved Summary")
step("generate again"); tap("Menu", "Generate Again")
step("previous chapter from 4 (cached)"); at("Chapter 4", 10); p:onChapterSummariserPreviousChapter()
step("previous chapter from 5 (new)"); at("Chapter 5", 600); p:onChapterSummariserPreviousChapter()
step("previous chapter from 1"); at("Chapter 1", 0); p:onChapterSummariserPreviousChapter()
step("this chapter so far ch5"); at("Chapter 5", 600); p:onChapterSummariserThisChapterSoFar()
step("this chapter so far ch1 start"); at("Chapter 1", 5); p:onChapterSummariserThisChapterSoFar()
step("brief chapter summary"); at("Chapter 5", 600); p:onChapterSummariserBriefChapterSummary(); tap("Menu", "Chapter 2")
step("book memory progress"); p:openBookMemoryMenu(); tap("Menu", "Chapter Progress List")
step("brief summary before chapters"); at("Foreword", 10); p:onChapterSummariserBriefChapterSummary()

step("long foreword, extended"); p:setDetailedSummaryLength("extended"); at("Chapter 2", 0)
p:onChapterSummariserChooseChapter(); tap("Menu", "Foreword")
step("cover, partial response"); p:setDetailedSummaryLength("short")
CONFIG.gemini = function() return "Half a recap", "stopped early", { partial = true } end
p:onChapterSummariserChooseChapter(); tap("Menu", "Cover")
step("acknowledgements, warning"); CONFIG.gemini = function() return "Recap text", "a warning", { partial = false } end
p:onChapterSummariserChooseChapter(); tap("Menu", "Acknowledgements")
step("gemini 429 on chapter 5"); CONFIG.gemini = function() return nil, "HTTP 429 quota" end
p:onChapterSummariserChooseChapter(); tap("Menu", "Chapter 5")
step("bad memory json"); CONFIG.gemini = function() return "not json at all" end
p:onChapterSummariserChooseChapter(); tap("Menu", "Chapter 5")
step("this chapter so far error"); p:onChapterSummariserThisChapterSoFar()
step("subprocess crash"); CONFIG.gemini = function() error("boom") end
p:onChapterSummariserChooseChapter(); tap("Menu", "Cover")
CONFIG.gemini = defaultGemini
step("dismissed"); CONFIG.dismiss = true
p:onChapterSummariserChooseChapter(); tap("Menu", "Chapter 5")
p:onChapterSummariserThisChapterSoFar()
CONFIG.dismiss = false
step("after dismiss, works"); p:onChapterSummariserChooseChapter(); tap("Menu", "Chapter 5")

step("delete saved summary, cancelled"); at("Chapter 5", 600)
p:onChapterSummariserChooseChapter(); tap("Menu", "Chapter 3"); tap("Menu", "Delete Saved Summary"); confirm(false)
step("delete saved summary, confirmed")
p:onChapterSummariserChooseChapter(); tap("Menu", "Chapter 3"); tap("Menu", "Delete Saved Summary"); confirm(true)
step("after delete, chapter 3 generates fresh")
p:onChapterSummariserChooseChapter(); tap("Menu", "Chapter 3")
step("previous chapter gesture still opens saved recap")
at("Chapter 4", 10); p:onChapterSummariserPreviousChapter()

-- Google "busy" replies (HTTP 500/502/503/504) are tried again after a pause;
-- nothing else is.
local function failing(status, times, message)
    local calls = 0
    return function(prompt, n)
        calls = calls + 1
        if calls <= times then return nil, message, status and { http_status = status } or nil end
        return defaultGemini(prompt, n)
    end
end
at("Chapter 5", 600)
step("gemini busy twice, then works"); CONFIG.gemini = failing(503, 2, "Google's service is busy or unavailable (HTTP 503). Spikes in demand.")
p:onChapterSummariserThisChapterSoFar()
step("gemini busy every time"); CONFIG.gemini = failing(503, 99, "Google's service is busy or unavailable (HTTP 503). Spikes in demand.")
p:onChapterSummariserThisChapterSoFar()
step("gemini 502 once"); CONFIG.gemini = failing(502, 1, "Google's service is busy or unavailable (HTTP 502).")
p:onChapterSummariserThisChapterSoFar()
step("quota 429 not retried"); CONFIG.gemini = failing(429, 1, "Google's generation quota or rate limit was reached (HTTP 429). No retry was made.")
p:onChapterSummariserThisChapterSoFar()
step("timeout not retried"); CONFIG.gemini = failing(nil, 1, "The Gemini request did not complete. No retry was made because Google may already have received it.")
p:onChapterSummariserThisChapterSoFar()
step("recap with memory: busy once, then works"); CONFIG.gemini = failing(503, 1, "Google's service is busy or unavailable (HTTP 503).")
p:onChapterSummariserChooseChapter(); tap("Menu", "Chapter 5"); tap("Menu", "Generate Again")
CONFIG.gemini = defaultGemini

-- Summarise Page Range: temporary, detailed, never past the current page.
local function pageOf(off) return math.floor(off / PAGE) + 1 end
local function rangeDialog(from, to)
    CONFIG.fields = { from, to }
    local w = lastShown("MultiInputDialog")
    LOG[#LOG + 1] = { kind = "rangedialog", data = { title = w.title,
        from = w.fields[1].text, to = w.fields[2].text, to_label = w.fields[2].description } }
    return w.buttons[1][2].callback()
end
-- Wraps Gemini to prove the text sent is exactly the chosen pages: nothing
-- before them and nothing after them (in particular, nothing unread).
local sent = {}
local function guarded()
    sent = {}
    return function(prompt, n)
        local whole = prompt:match("PASSAGE TEXT BEGINS\n(.*)\nPASSAGE TEXT ENDS")
        local section = prompt:match("SOURCE TEXT BEGINS\n(.*)\nSECTION SOURCE TEXT ENDS")
        if whole or section then sent[#sent + 1] = whole or section end
        return defaultGemini(prompt, n)
    end
end
local function checkSent(from_page, to_page)
    local squash = function(t) return (t:gsub("%s+", "")) end
    local expected = doc.text:sub((from_page - 1) * PAGE + 1, to_page * PAGE)
    LOG[#LOG + 1] = { kind = "spoilercheck", data = {
        requests_with_text = #sent,
        exactly_the_chosen_pages = squash(table.concat(sent)) == squash(expected) } }
end
at("Chapter 4", 1100)
local cur = pageOf(doc.pos)
step("page range: menu item and dialog defaults"); p:onChapterSummariserPageRange()
step("page range: end after current page refused"); rangeDialog(tostring(pageOf(chapterStart("Chapter 4"))), tostring(cur + 1))
step("page range: start after end refused"); rangeDialog(tostring(cur), tostring(cur - 1))
step("page range: not a number"); rangeDialog("abc", tostring(cur))
step("page range: page 0"); rangeDialog("0", tostring(cur))
step("page range: start of chapter to current page"); CONFIG.gemini = guarded()
rangeDialog(tostring(pageOf(chapterStart("Chapter 4"))), tostring(cur)); checkSent(pageOf(chapterStart("Chapter 4")), cur)
step("page range: single earlier page"); CONFIG.gemini = guarded()
rangeDialog(tostring(cur - 1), tostring(cur - 1)); checkSent(cur - 1, cur - 1)
step("page range: across chapters"); CONFIG.gemini = guarded()
rangeDialog(tostring(pageOf(chapterStart("Chapter 2"))), tostring(cur)); checkSent(pageOf(chapterStart("Chapter 2")), cur)
step("page range: very long range is split"); CONFIG.gemini = guarded()
rangeDialog("2", tostring(cur)); checkSent(2, cur)
step("page range: cancel"); p:onChapterSummariserPageRange(); lastShown("MultiInputDialog").buttons[1][1].callback()
CONFIG.gemini = defaultGemini

-- Final saved data.
step("saved data")
local function deepcopy(v) if type(v) ~= "table" then return v end local o = {} for k, x in pairs(v) do o[k] = deepcopy(x) end return o end
LOG[#LOG + 1] = { kind = "store", data = deepcopy(SETTINGS_STORE_REF) }
LOG[#LOG + 1] = { kind = "gemini_calls", data = GEMINI_CALLS }
LOG[#LOG + 1] = { kind = "reader_position", data = doc.pos }

-- The Wi-Fi scenario is reported separately: it is meant to behave differently.
WIFI = {}
local mark = #LOG
CONFIG.online = "no"; at("Chapter 5", 600); p:onChapterSummariserThisChapterSoFar()
CONFIG.online = "yes"; p:onChapterSummariserThisChapterSoFar()
p:onChapterSummariserChooseChapter(); tap("Menu", "Chapter 1")
for i = mark + 1, #LOG do WIFI[#WIFI + 1] = LOG[i] end
for i = #LOG, mark + 1, -1 do LOG[i] = nil end
