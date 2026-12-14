-- Behaviour checks: each one states what should happen. FAILURES lists the ones that don't.
FAILURES = {}
local function check(name, got, want)
    if got ~= want then
        FAILURES[#FAILURES + 1] = name .. "\n       got:  " .. tostring(got) .. "\n       want: " .. tostring(want)
    end
end

local Plugin = dofile(PLUGIN_MAIN)
local common = require("chapter_summariser/common")
local note = common.compactQuickNote

-- Brief summaries --------------------------------------------------------
local kept = {
    "They started at about 4 A.M., to cook breakfast.",
    "Mr. Smith met C.C. Jones for 3.5 hours.",
    'She shouted "Go." Then he left.',
    '"Why?" she asked. Nobody answered.',
}
for _, text in ipairs(kept) do check("note kept as written: " .. text, note(text), text) end

local function words(n, tag)
    local out = {}
    for i = 1, n do out[i] = tag end
    return table.concat(out, " ") .. "."
end
local long_recap = "THE ARRIVAL\n\n" .. words(20, "Open") .. " " .. words(20, "Middle")
    .. " " .. words(20, "More") .. "\n\nTHE END\n\n" .. words(15, "Ending")
check("fallback note keeps the opening and the ending", note(long_recap),
    words(20, "Open") .. " " .. words(20, "Middle") .. " " .. words(15, "Ending"))

local function newPlugin(doc)
    return Plugin:new{ ui = { document = doc, doc_props = { display_title = "Test Book" },
                              menu = { registerToMainMenu = function() end } } }
end

do
    local p = newPlugin()
    p.book_memories = { key = { chapters = {} } }
    local model_note = words(30, "Start") .. " " .. words(30, "Finish")
    p:applyMemoryUpdates({ book_key = "key", chapter_meta = { [1] = { section_count = 1, title = "1", xpointer = "x" } } },
        { { chapter_index = 1, section_index = 1, section_count = 1, memory_update = "Memory.", quick_note = model_note } })
    check("a 60-word note from Gemini is kept whole", p.book_memories.key.chapters["1"].quick_note, model_note)
end

-- Last chapter and back pages ---------------------------------------------
local function book(spec)
    local text, toc = "", {}
    for i, part in ipairs(spec) do
        toc[i] = { title = part[1], off = #text, depth = part[3] or 1 }
        text = text .. part[2] .. "\n\n"
    end
    return makeDoc(text, toc)
end
local function lastChapterText(doc)
    local p = newPlugin(doc)
    local story = p:getStoryEntries(p:getTOC(doc))
    local text = p:extractChapterText(doc, story[#story], p:findStoryEndBoundary(doc, story, #story))
    return (text:gsub("%s+", " "))
end
local back_pages = { "About the Author", "Acknowledgments", "Author’s Note", "AFTERWORD", "Copyright",
    "About Stephen King", "By Stephen King", "Excerpt from Doctor Sleep", "Teaser chapter",
    "From the Author of LATER… Don’t Miss JOYLAND" }
for _, title in ipairs(back_pages) do
    check("last chapter stops before " .. title,
        lastChapterText(book{ { "Chapter 1", "One." }, { "Chapter 2", "Two." }, { title, "Extra." } }), "Two.")
end
for _, title in ipairs({ "Coda", "Part Five", "Conclusion", "Until You Sleep" }) do
    check("last chapter still includes " .. title,
        lastChapterText(book{ { "Chapter 1", "One." }, { "Chapter 2", "Two." }, { title, "Story." } }),
        "Two. Story.")
end
check("a Notes heading inside the last chapter stays in it",
    lastChapterText(book{ { "Chapter 1", "One." }, { "Chapter 2", "Two." }, { "Notes", "Inside.", 2 } }),
    "Two. Inside.")

do
    local doc = book{ { "Chapter 1", "One." }, { "Chapter 2", string.rep("Two. ", 300) },
        { "About the Author", string.rep("Bio. ", 600) } }
    local p = newPlugin(doc)
    local story = p:getStoryEntries(p:getTOC(doc))
    doc.pos = #doc.text - 10
    local index, cutoff, page, pages = p:getThisChapterSoFarPosition(doc, story)
    check("in the back pages, This Chapter So Far stops at the chapter end",
        doc:getTextFromXPointers(story[index].xpointer, cutoff):find("Bio", 1, true), nil)
    check("and never shows a page beyond the chapter", page, pages)
end

-- Catching up Book Memory --------------------------------------------------
local json = require("json")
local function memoryGemini(prompt)
    local data = json.decode(prompt:match("INPUT DATA %(JSON%):\n(.*)$"))
    local updates, target = {}, nil
    for _, u in ipairs(data.source_units) do
        updates[#updates + 1] = { unit_id = u.unit_id, memory_update = "Memory.", quick_note = "Note." }
        if u.final_section_of_target then target = "Recap." end
    end
    return json.encode({ memory_updates = updates, target_summary = target }), nil, { partial = false }
end

local function fresh()
    for path in pairs(SETTINGS_STORE_REF) do SETTINGS_STORE_REF[path] = nil end
    for i = #SHOWN, 1, -1 do SHOWN[i] = nil end
    CONFIG.gemini, CONFIG.dismiss, GEMINI_CALLS = memoryGemini, false, 0
end
local four = { { "Chapter 1", "One." }, { "Chapter 2", "Two." }, { "Chapter 3", "Three." }, { "Chapter 4", "Four." } }
local function reader(doc)
    local p = newPlugin(doc)
    p.settings.data.gemini_api_key = "KEY"
    return p
end
local function summarise(p, doc, chapter)
    local toc = p:getTOC(doc)
    local story = p:getStoryEntries(toc)
    local text = p:extractChapterText(doc, story[chapter], p:findStoryEndBoundary(doc, story, chapter))
    p:summariseSelectedChapter(doc, toc, story[chapter], text, story, chapter)
end
local function savedChapters(p, doc)
    local toc = p:getTOC(doc)
    local unused, record = p:getBookMemoryRecord(doc, toc)
    local story, found = p:getStoryEntries(toc), {}
    for i = 1, #story do
        if p:hasChapterMemory(record, i, story[i]) then found[#found + 1] = i end
    end
    return table.concat(found, ",")
end
local function lastMessage()
    for i = #SHOWN, 1, -1 do if SHOWN[i].kind == "InfoMessage" then return SHOWN[i].text end end
end

do
    fresh()
    local doc = book(four)
    local p = reader(doc)
    local progress = {}
    CONFIG.dismiss = function(text) progress[#progress + 1] = text; return #progress == 3 end
    summarise(p, doc, 4)
    check("cancelling keeps the chapters already done", savedChapters(p, doc), "1,2")
    check("progress says how far the catch-up is", progress[2] and progress[2]:find("2 of 4", 1, true) ~= nil, true)
    check("cancel message says what was saved",
        lastMessage() and lastMessage():find("2 earlier chapters", 1, true) ~= nil, true)
    CONFIG.dismiss, GEMINI_CALLS = false, 0
    summarise(p, doc, 4)
    check("next time only the unfinished chapters are requested", GEMINI_CALLS, 2)
    check("and the catch-up completes", savedChapters(p, doc), "1,2,3,4")
end

-- Book file changes ---------------------------------------------------------
local function memorised(spec)
    fresh()
    CONFIG.mtime = nil
    local doc = book(spec)
    local p = reader(doc)
    summarise(p, doc, #spec)
    return p, doc
end
local function changed(p, spec)
    CONFIG.mtime = 1800000000 -- the file was written again
    local doc = book(spec)
    p.ui.document = doc
    return doc
end

do
    local p = memorised(four)
    local doc = changed(p, four)
    check("re-sending the same book keeps its memory", savedChapters(p, doc), "1,2,3,4")
end
do
    local p = memorised(four)
    local spec = { { "Cover", "A new cover page from Calibre." } }
    for _, part in ipairs(four) do spec[#spec + 1] = part end
    local doc = changed(p, spec)
    check("memory follows chapters that have moved", savedChapters(p, doc), "1,2,3,4")
end
do
    local p = memorised(four)
    local doc = changed(p, { four[1], { "Chapter 2", "Rewritten." }, four[3], four[4] })
    check("a chapter whose text changed is not reused", savedChapters(p, doc), "1,3,4")
end
do
    local p = memorised(four)
    local doc = changed(p, { { "Chapter 1", "New." }, { "Chapter 2", "Book." }, { "Chapter 3", "Entirely" },
        { "Chapter 4", "Different." } })
    check("a different book under the same name gets none of it", savedChapters(p, doc), "")
    doc = changed(p, four)
    CONFIG.mtime = 1900000000
    check("and nothing was destroyed: the first book gets it back", savedChapters(p, doc), "1,2,3,4")
end
do
    -- Saved before this version, the last chapter's text included the back pages.
    local spec = { four[1], four[2], { "About the Author", "Bio." } }
    fresh()
    CONFIG.mtime = nil
    local doc = book(spec)
    local p = reader(doc)
    local toc = p:getTOC(doc)
    local unused, record = p:getBookMemoryRecord(doc, toc)
    record.chapters["2"] = { title = "Chapter 2", xpointer = toc[2].xpointer, complete = true,
        source_fingerprint = common.fingerprintText(common.trimText(doc.text:sub(toc[2].xpointer:match("%d+") + 1))),
        memory_update = "Old.", memory_prompt_version = common.MEMORY_UPDATE_PROMPT_VERSION }
    doc = changed(p, spec)
    check("older memory of a last chapter with back pages is kept", savedChapters(p, doc), "2")
end
do
    local p = memorised(four)
    local doc = changed(p, four)
    local prompt
    CONFIG.gemini = function(text) prompt = text; return "So far.", nil, { partial = false } end
    doc.pos = doc:getToc()[4].xpointer:match("%d+") + 2
    p:onChapterSummariserThisChapterSoFar()
    check("This Chapter So Far still has the earlier notes after a change",
        prompt ~= nil and prompt:find("Note.", 1, true) ~= nil, true)
end
CONFIG.mtime = nil

-- One set of recap instructions ---------------------------------------------
do
    fresh()
    local doc = book(four)
    local p = reader(doc)
    local prompts = {}
    CONFIG.gemini = function(prompt) prompts[#prompts + 1] = prompt; return memoryGemini(prompt) end
    for _, length in ipairs({ "short", "standard", "extended" }) do
        p:setDetailedSummaryLength(length)
        for i = #prompts, 1, -1 do prompts[i] = nil end
        summarise(p, doc, 4)
        local alone = p:buildSummaryPrompt("Chapter 4", "Four.")
        local guidance = alone:sub(alone:find("SOURCE FIDELITY AND CHAPTER IDENTITY", 1, true),
            alone:find("CHAPTER TEXT BEGINS", 1, true) - 1):gsub("%s+$", "")
        local request = prompts[#prompts]
        check("a story chapter gets the full " .. length .. " recap instructions",
            request:find(guidance, 1, true) ~= nil, true)
        for _, rule in ipairs({ "flashbacks count as chapter content",
            "do not merge them", "say who says or concludes it" }) do
            check(length .. " recap is told: " .. rule, guidance:find(rule, 1, true) ~= nil, true)
        end
        check("with no competing rule about headings (" .. length .. ")",
            request:find("at most one or two", 1, true), nil)
        p:removeCachedSummary(p:getCacheKey(doc, p:getStoryEntries(p:getTOC(doc))[4]))
        if length == "short" then
            check("the catch-up ran as four requests", #prompts, 4)
            check("catch-up chapters are not told how to write a recap",
                prompts[1]:find("SHORT RECAP", 1, true), nil)
            check("and are told to return no recap",
                prompts[1]:find("set target_summary to null", 1, true) ~= nil, true)
        end
    end
end

-- Screens and menus ----------------------------------------------------------
local function last(kind)
    for i = #SHOWN, 1, -1 do if SHOWN[i].kind == kind then return SHOWN[i] end end
end
local function item(menu, label)
    for _, it in ipairs(menu.item_table) do
        if it.text and it.text:find(label, 1, true) then return it end
    end
end
local function at(doc, chapter) doc.pos = doc:getToc()[chapter].xpointer:match("%d+") + 2 end
local function staysOpen(menu, label)
    local closed, old = false, menu.close_callback
    menu.close_callback = function() closed = true end
    menu:onMenuSelect(item(menu, label))
    menu.close_callback = old
    return not closed
end

do
    local p, doc = memorised(four)
    at(doc, 4)
    p:openBookMemoryMenu()
    check("Book Memory stays open behind what it opens", staysOpen(last("Menu"), "Brief Chapter Summary"), true)
    check("the list of brief summaries stays open behind a summary", staysOpen(last("Menu"), "Chapter 2"), true)
    summarise(p, doc, 4)
    check("the saved recap choices stay open behind the recap", staysOpen(last("Menu"), "View Saved"), true)

    p:onChapterSummariserChooseChapter()
    check("the chapter list opens on the current chapter", last("Menu").item_table.current, 4)
end

do
    fresh()
    local p = reader(book(four))
    local items = {}; p:addToMainMenu(items)
    local settings = item({ item_table = items.chapter_summariser.sub_item_table }, "Settings")
    local length = settings.sub_item_table and item({ item_table = settings.sub_item_table }, "Detailed Summary Length")
    local choices = length and length.sub_item_table
    check("Settings is a normal KOReader submenu", choices ~= nil, true)
    if choices then
        choices[3].callback()
        check("the chosen length is ticked",
            tostring(choices[3].radio) .. tostring(choices[3].checked_func()) .. tostring(choices[2].checked_func()),
            "truetruefalse")
        check("and saved", p:getDetailedSummaryLength(), "extended")
    end
end

local function chapters(n)
    local spec = {}
    for i = 1, n do spec[i] = { "Chapter " .. i, "Text " .. i .. "." } end
    return spec
end
do
    fresh()
    local doc = book(chapters(8))
    local p = reader(doc)
    summarise(p, doc, 8)
    local ask = last("ConfirmBox")
    check("a big catch-up asks first", ask ~= nil and ask.text:find("8", 1, true) ~= nil, true)
    check("and sends nothing until then", GEMINI_CALLS, 0)
    if ask then ask.ok_callback() end
    check("then does the catch-up", GEMINI_CALLS, 8)

    fresh()
    doc = book(chapters(5))
    p = reader(doc)
    summarise(p, doc, 5)
    check("a small catch-up just runs", tostring((last("ConfirmBox"))) .. " " .. GEMINI_CALLS, "nil 5")
end

do
    fresh()
    local doc = book(four)
    local p = reader(doc)
    at(doc, 4)
    summarise(p, doc, 2)
    local function button(side)
        local view = last("TextViewer")
        return view.buttons_table and view.buttons_table[1][side], view
    end
    local previous, view = button(1)
    local following = button(2)
    check("a recap has Previous and Next", previous ~= nil and following ~= nil, true)
    if previous then
        check("keeping KOReader's own buttons", view.add_default_buttons, true)
        check("Next reaches a finished chapter", following.enabled, true)
        following.callback()
        check("and opens it", last("TextViewer").title:find("Chapter 3", 1, true) ~= nil, true)
        check("Next never goes into the chapter being read", button(2).enabled, false)
        button(1).callback()
        check("Previous goes back one", last("TextViewer").title:find("Chapter 2", 1, true) ~= nil, true)
        button(1).callback()
        check("Previous stops at the first chapter", button(1).enabled, false)
    end
end

do
    local long = {}
    for _, name in ipairs({ "book_memory", "chapters", "menus", "page_range", "recaps", "storage", "task_runner" }) do
        local file = io.open((PLUGIN_MAIN:gsub("main%.lua$", "chapter_summariser/" .. name .. ".lua")))
        for text in file:read("*a"):gmatch('_%("(.-)"%)') do
            if #text > 100 then long[#long + 1] = name .. ": " .. text end
        end
        file:close()
    end
    check("on-screen messages are short", table.concat(long, "\n       "), "")
end

do
    local p, doc = memorised(four)
    at(doc, 4)
    summarise(p, doc, 4)
    local saved = last("Menu")
    p:openBookMemoryMenu()
    local memory = last("Menu")
    memory:onMenuSelect(item(memory, "Brief Chapter Summary"))
    local notes = last("Menu")
    p:onChapterSummariserChooseChapter()
    for name, menu in pairs({ saved = saved, memory = memory, notes = notes, chapters = last("Menu") }) do
        check("no keyboard letter boxes on the " .. name .. " list", menu.is_enable_shortcut, false)
    end
    local items, names = {}, {}
    p:addToMainMenu(items)
    for i, entry in ipairs(items.chapter_summariser.sub_item_table) do names[i] = entry.text end
    check("Page Range sits above This Chapter So Far", table.concat(names, ", "),
        "Summarise A Chapter, Book Memory, Summarise Previous Chapter, Summarise Page Range, This Chapter So Far, Settings")
end

-- Telling the reader that Google is busy -------------------------------------
local function busyThen(times, then_answer)
    local calls = 0
    return function(prompt, n)
        calls = calls + 1
        if calls <= times then return nil, "busy (HTTP 503).", { http_status = 503 } end
        return then_answer(prompt, n)
    end
end
local function progressShown(stop_at)
    local shown = {}
    CONFIG.dismiss = function(text) shown[#shown + 1] = text; return #shown == stop_at end
    return shown
end

do
    fresh()
    local doc = book(four)
    local p = reader(doc)
    local shown = progressShown()
    CONFIG.gemini = busyThen(2, memoryGemini)
    summarise(p, doc, 1)
    check("the screen says Google is busy while it retries",
        shown[2] and shown[2]:find("Google is busy", 1, true) ~= nil, true)
    check("and which try it is", shown[3] and shown[3]:find("try 3 of 4", 1, true) ~= nil, true)
    check("then the recap arrives", last("TextViewer") ~= nil and GEMINI_CALLS, 3)

    fresh()
    doc = book(four)
    p = reader(doc)
    local catching = progressShown()
    CONFIG.gemini = busyThen(1, memoryGemini)
    summarise(p, doc, 2)
    check("catching up, the busy screen says 'Tap to stop' only once",
        select(2, tostring(catching[2]):gsub("Tap to stop", "")), 1)

    fresh()
    doc = book(four)
    p = reader(doc)
    progressShown(2)
    CONFIG.gemini = busyThen(99, memoryGemini)
    summarise(p, doc, 1)
    check("tapping during the wait stops it, with no more requests", GEMINI_CALLS, 1)

    fresh()
    doc = book(four)
    p = reader(doc)
    shown = progressShown()
    CONFIG.gemini = busyThen(99, memoryGemini)
    summarise(p, doc, 1)
    check("it still gives up after four tries", GEMINI_CALLS, 4)
    check("and says so", lastMessage():find("4 times", 1, true) ~= nil, true)

    fresh()
    p = reader(book(four))
    local calls = 0
    CONFIG.gemini = function()
        calls = calls + 1
        if calls == 2 then return nil, "busy (HTTP 503).", { http_status = 503 } end
        return "Part.", nil, { partial = false }
    end
    p:runSummaryGeneration("KEY", "Title", "Book", { "First half.", "Second half." })
    check("a busy reply partway through never repeats finished sections", GEMINI_CALLS, 4)
end
CONFIG.dismiss = false
