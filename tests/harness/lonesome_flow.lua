os.time = function() return 1700000000 end
local json = require("json")
local parts, toc_spec, cursor = {}, {}, 0
for _, e in ipairs(json.decode(io.open(HARNESS_DIR .. "/lonesome_toc.json"):read("*a"))) do
    -- Each TOC entry starts its own file, so it starts on a fresh page, as in this EPUB.
    local pad = (PAGE - cursor % PAGE) % PAGE
    parts[#parts + 1] = string.rep(" ", pad); cursor = cursor + pad
    toc_spec[#toc_spec + 1] = { title = e.title, off = cursor, depth = e.depth }
    local body = {}
    local n = e.title:match("^%d+$") and 24 or 1
    for i = 1, n do body[#body + 1] = "[" .. e.title .. "] paragraph " .. i .. " of synthetic test text, long enough to fill some of the page.\n\n" end
    body = table.concat(body); parts[#parts + 1] = body; cursor = cursor + #body
end
local doc = makeDoc(table.concat(parts), toc_spec)
CONFIG.gemini = function(prompt)
    if prompt:find("story-memory", 1, true) then
        local data = json.decode(prompt:match("INPUT DATA %(JSON%):\n(.*)$"))
        local u = {}
        for _, s in ipairs(data.source_units) do u[#u + 1] = { unit_id = s.unit_id, memory_update = "m", quick_note = "q " .. s.source_text:sub(1, 8) } end
        return json.encode({ memory_updates = u, target_summary = "RECAP of " .. data.source_units[1].source_text:sub(1, 6) })
    end
    return "So far: " .. (prompt:match("SOURCE BEGINS\n(.-)\n") or "?"):sub(1, 6)
end
local Plugin = dofile(PLUGIN_MAIN)
local p = Plugin:new{ ui = { document = doc, doc_props = { display_title = "Lonesome Dove", language = "en" }, menu = { registerToMainMenu = function() end } } }
p.settings:saveSetting("gemini_api_key", "K")
local function at(title, page) for _, t in ipairs(toc_spec) do if t.title == title then doc.pos = t.off + (page - 1) * PAGE + 5 end end end
local function last() local w = SHOWN[#SHOWN]; return (w.kind or "") .. ": " .. ((w.title and (w.title .. " | ")) or "") .. tostring(w.text or ""):gsub("\n", " / "):sub(1, 70) end
RESULTS = {}
local function rec(label) RESULTS[#RESULTS + 1] = string.format("%-44s -> %s", label, last()) end
at("1", 3); p:onChapterSummariserThisChapterSoFar(); rec("ch 1, page 3: This Chapter So Far")
at("1", 3); p:onChapterSummariserPreviousChapter(); rec("ch 1, page 3: Previous Chapter")
at("1", 3); p:onChapterSummariserChooseChapter(); RESULTS[#RESULTS + 1] = string.format("%-44s -> %s", "ch 1, page 3: picker subtitle", tostring(SHOWN[#SHOWN].subtitle))
at("3", 2); p:onChapterSummariserPreviousChapter(); rec("ch 3, page 2: Previous Chapter (gesture)")
at("26", 1); p:onChapterSummariserPreviousChapter(); rec("ch 26 (start of PART II): Previous Chapter")
at("26", 1); p:onChapterSummariserThisChapterSoFar(); rec("ch 26, page 1: This Chapter So Far")
at("4", 1); p:onChapterSummariserBriefChapterSummary(); RESULTS[#RESULTS + 1] = string.format("%-44s -> %s", "ch 4: Brief Chapter Summary list", table.concat((function() local t = {} for i, it in ipairs(SHOWN[#SHOWN].item_table or {}) do t[i] = it.text end return t end)(), ", "))
at("Epigraph", 1); p:onChapterSummariserThisChapterSoFar(); rec("Epigraph: This Chapter So Far")
