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
    return Plugin:new{ ui = { document = doc, doc_props = { display_title = "Test Book", language = "en" },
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
    return nil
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
    local settings = item({ item_table = items.chapter_summariser.sub_item_table_func() }, "Settings")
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
    for i, entry in ipairs(items.chapter_summariser.sub_item_table_func()) do names[i] = entry.text end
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

-- Recaps that run while the reader carries on reading ------------------------
local function find(items, label)
    for _, item in ipairs(items or {}) do
        local text = item.text_func and item.text_func() or item.text
        if text and text:find(label, 1, true) then return item, text end
    end
end
local function menuItem(p, label)
    local menu = {}; p:addToMainMenu(menu)
    local entry = menu.chapter_summariser
    return find(entry.sub_item_table_func and entry.sub_item_table_func() or entry.sub_item_table, label)
end
local function shownLast(kind)
    for i = #SHOWN, 1, -1 do if SHOWN[i].kind == kind then return SHOWN[i] end end
end
local function background(spec)
    fresh()
    CONFIG.background, CONFIG.hold = true, false
    for i = #SCHEDULED, 1, -1 do SCHEDULED[i] = nil end
    STANDBY, CANCELLED = 0, 0
    local doc = book(spec or four)
    return reader(doc), doc
end

do
    local p, doc = background()
    CONFIG.hold = true
    local progress = 0
    CONFIG.dismiss = function() progress = progress + 1; return false end
    summarise(p, doc, 1)
    check("starting a recap shows no blocking screen", progress, 0)
    check("it says to carry on reading", tostring(lastMessage()):find("Carry on reading", 1, true) ~= nil, true)
    check("the device is kept awake", STANDBY, 1)
    check("the menu can stop it", menuItem(p, "Stop generating (Chapter 1") ~= nil, true)
    summarise(p, doc, 2)
    check("a second request is refused", tostring(lastMessage()):find("already being generated", 1, true) ~= nil, true)
    check("and sends nothing", GEMINI_CALLS, 1)
    CONFIG.hold = false
    runScheduled()
    check("when done it asks, rather than taking over the page", shownLast("TextViewer"), nil)
    local box = shownLast("ConfirmBox")
    check("with a Recap ready box", box and box.text:find("Recap ready", 1, true) ~= nil, true)
    check("the device may sleep again", STANDBY, 0)
    check("the menu no longer offers Stop", menuItem(p, "Stop generating"), nil)
    check("and offers the recap", menuItem(p, "Read recap: Chapter 1") ~= nil, true)
    box.ok_callback()
    check("Read now opens it", shownLast("TextViewer") ~= nil, true)
    check("after which the menu item goes", menuItem(p, "Read recap"), nil)
end

do
    local p, doc = background()
    summarise(p, doc, 1)
    runScheduled()
    menuItem(p, "Read recap").callback()
    check("Later: the recap opens from the menu", shownLast("TextViewer") ~= nil, true)
end

do
    local p, doc = background()
    summarise(p, doc, 4)
    runScheduled(2) -- two chapters finish
    menuItem(p, "Stop generating (Chapter 4, 3 of 4)").callback()
    local calls = GEMINI_CALLS
    runScheduled()
    check("stopping cancels the request", CANCELLED, 1)
    check("sends no more", GEMINI_CALLS, calls)
    check("keeps the finished chapters", savedChapters(p, doc), "1,2")
    check("says what was saved", tostring(lastMessage()):find("2 earlier chapters", 1, true) ~= nil, true)
    check("and lets the device sleep", STANDBY, 0)
    CONFIG.gemini = memoryGemini
    summarise(p, doc, 4)
    runScheduled()
    check("a new request can start afterwards", savedChapters(p, doc), "1,2,3,4")
end

do
    local p, doc = background()
    CONFIG.gemini = busyThen(2, memoryGemini)
    summarise(p, doc, 1)
    runScheduled(1)
    check("the menu says Google is busy", menuItem(p, "Google busy, try 2 of 4") ~= nil, true)
    local slept = 0
    for _, e in ipairs(LOG) do if e.kind == "sleep" then slept = slept + 1 end end
    runScheduled()
    local after = 0
    for _, e in ipairs(LOG) do if e.kind == "sleep" then after = after + 1 end end
    check("waiting never freezes KOReader", after - slept, 0)
    check("and the recap arrives", GEMINI_CALLS == 3 and shownLast("ConfirmBox") ~= nil, true)
end

do
    local p, doc = background()
    summarise(p, doc, 1)
    CONFIG.hold = true
    -- The reader closes the book and opens KOReader's plugin again elsewhere,
    -- which saves something of its own while the request is still out.
    p.ui.document = nil
    local elsewhere = book(four)
    elsewhere.file = "/books/Another.epub"
    local other = newPlugin(elsewhere)
    other:saveSummaryToCache("other-key", "Another book's recap.", "Elsewhere", "Other", "fp")
    CONFIG.hold = false
    runScheduled()
    shownLast("ConfirmBox").ok_callback()
    local saved = newPlugin(elsewhere).summary_cache
    local count = 0
    for _ in pairs(saved) do count = count + 1 end
    check("a recap finishing later overwrites nothing saved meanwhile", count, 2)
    local viewer = shownLast("TextViewer")
    check("it still opens after the book closed", viewer ~= nil, true)
    check("without chapter buttons for a book that isn't open", viewer and viewer.buttons_table, nil)
end

do
    local p, doc = background()
    CONFIG.gemini = function() return nil, "No internet." end
    summarise(p, doc, 1)
    runScheduled()
    check("a failure is reported", tostring(lastMessage()):find("No internet", 1, true) ~= nil, true)
    check("and frees everything", STANDBY == 0 and menuItem(p, "Stop generating") == nil, true)
end

do
    local p, doc = background()
    doc.pos = 8
    CONFIG.gemini = function() return "So far.", nil, { partial = false } end
    local story = p:getStoryEntries(p:getTOC(doc))
    p:openThisChapterSoFar(doc, p:getTOC(doc), story)
    runScheduled()
    check("This Chapter So Far also waits to be asked for", shownLast("TextViewer"), nil)
    check("and is offered in the menu", menuItem(p, "Read recap: This Chapter So Far") ~= nil, true)
end
CONFIG.background = false

-- The real background request, against a stand-in for curl --------------------
do
    local Client = dofile(PLUGIN_MAIN:gsub("main%.lua$", "chapter_summariser/gemini_client.lua"))
    local root = os.tmpname() .. ".d"
    os.execute("mkdir -p '" .. root .. "'")
    local function fakeCurl(name, body)
        local path = root .. "/" .. name
        local f = io.open(path, "w")
        f:write("#!/bin/sh\n" .. [[
while [ $# -gt 0 ]; do [ "$1" = "-o" ] && out="$2"; shift; done
]] .. body)
        f:close()
        os.execute("chmod +x '" .. path .. "'")
        return path
    end
    local function exists(path) local f = io.open(path); if f then f:close() end; return f ~= nil end
    local function await(job)
        for _ = 1, 200 do
            local result = { Client.poll(job) }
            if result[1] then return unpack(result, 2) end
            os.execute("sleep 0.05")
        end
    end
    local good = fakeCurl("good", [[
sleep 0.4
printf '{"candidates":[{"finishReason":"STOP","content":{"parts":[{"text":"Recap."}]}}]}' > "$out"
printf '\n__CHAPTER_SUMMARISER_HTTP__200;x\n'
]])
    local job = Client.start("SECRET", "model", "Prompt", { curl = good, dir = root .. "/jobs" })
    check("start returns before the reply", job ~= nil and Client.poll(job), false)
    check("the reply arrives", (await(job)), "Recap.")
    check("and the job folder, key and all, is removed", exists(job.folder .. "/body"), false)

    local busy = fakeCurl("busy", [[
printf '{"error":{"message":"busy"}}' > "$out"
printf '\n__CHAPTER_SUMMARISER_HTTP__503;x\n'
]])
    local text, err, metadata = await(Client.start("SECRET", "model", "Prompt", { curl = busy, dir = root .. "/jobs" }))
    check("a busy reply is reported as before", text == nil and metadata and metadata.http_status, 503)

    local slow = fakeCurl("slow", "sleep 2; touch '" .. root .. "/finished'\n")
    job = Client.start("SECRET", "model", "Prompt", { curl = slow, dir = root .. "/jobs" })
    os.execute("sleep 0.3")
    Client.cancel(job)
    os.execute("sleep 0.3")
    check("cancel removes the key", exists(job.folder .. "/cfg"), false)
    check("and leaves nothing behind", exists(job.folder .. "/body"), false)

    -- The ordinary, waiting request goes through the same curl settings.
    local plain = fakeCurl("plain", [[
printf '{"candidates":[{"finishReason":"STOP","content":{"parts":[{"text":"Plain recap."}]}}]}'
printf '\n__CHAPTER_SUMMARISER_HTTP__200;x\n'
]])
    -- The test Lua has no io.popen, so it is stood in for here.
    local real_popen = io.popen
    io.popen = function(command)
        if command:find("command -v curl", 1, true) then
            return { read = function() return plain end, close = function() return true end }
        end
        local out = root .. "/popen.out"
        os.execute(command .. " >'" .. out .. "'")
        local f = io.open(out, "rb")
        return { read = function() return f:read("*a") end, close = function() return f:close() end }
    end
    local ok, got = pcall(Client.generate, "SECRET", "model", "Prompt")
    io.popen = real_popen
    check("the waiting request still works", ok and got or tostring(got), "Plain recap.")
    os.execute("rm -rf '" .. root .. "'")
end

-- Recap language --------------------------------------------------------------
local function prompts()
    local out = {}
    for _, e in ipairs(LOG) do if e.kind == "gemini" then out[#out + 1] = e.data.prompt end end
    return out
end
local function clearLog() for i = #LOG, 1, -1 do LOG[i] = nil end end

-- Runs every kind of request and returns the prompts that were sent.
local function everyRequest(language, choice)
    fresh()
    clearLog()
    CONFIG.gemini = function(prompt)
        if prompt:find("INPUT DATA (JSON):", 1, true) then return memoryGemini(prompt) end
        return "Text.", nil, { partial = false }
    end
    local doc = book(four)
    local p = reader(doc)
    p.ui.doc_props.language = language
    if choice then p:setRecapLanguage(choice) end
    local story = p:getStoryEntries(p:getTOC(doc))
    summarise(p, doc, 2)                                                    -- Book Memory and recap
    p:runSummaryGeneration("KEY", "Title", "Book", { "First half.", "Second half." }) -- long chapter
    doc.pos = doc:getToc()[3].xpointer:match("%d+") + 2
    p:openThisChapterSoFar(doc, p:getTOC(doc), story)
    p:runPageRangeSummary("KEY", "Pages 1", "", "Some pages.")
    return prompts()
end

-- How many prompts contain the text.
local function containing(list, text)
    local n = 0
    for _, prompt in ipairs(list) do if prompt:find(text, 1, true) then n = n + 1 end end
    return n
end

do
    local german = everyRequest("de")
    check("every kind of request was tried", #german, 7)
    check("a German book: every request asks for German", containing(german, "in German"), #german)
    check("JSON keys are left alone", containing(german, "keep its keys exactly as written"), #german)

    local english = everyRequest("en")
    check("an English book: no language instruction at all", containing(english, "OUTPUT LANGUAGE"), 0)
    local british = everyRequest("en-GB")
    check("British English counts as English", containing(british, "OUTPUT LANGUAGE"), 0)

    for _, code in ipairs({ "de-DE", "ger", "DEU", "German", "de_AT" }) do
        check("metadata " .. code .. " means German", containing(everyRequest(code), "in German"), 7)
    end
    check("French", containing(everyRequest("fr"), "in French"), 7)
    check("a code with no name here is passed on",
        containing(everyRequest("cy"), 'language code "cy"'), 7)
    for _, missing in ipairs({ "", "und", "mul" }) do
        check("language '" .. missing .. "' falls back to the book text",
            containing(everyRequest(missing), "same language as the book text"), 7)
    end
    check("no language recorded falls back to the book text",
        containing(everyRequest(nil), "same language as the book text"), 7)

    check("Always English on a German book asks for English",
        containing(everyRequest("de", "english"), "in English"), 7)
    check("Always English on an English book changes nothing",
        containing(everyRequest("en", "english"), "OUTPUT LANGUAGE"), 0)
end

do
    fresh()
    local doc = book(four)
    local p = reader(doc)
    check("book's language is the default", p:getRecapLanguage(), "book")
    local menu; menu = item({ item_table = p:getSettingsMenuItems() }, "Recap Language")
    local choices = menu and menu.sub_item_table
    check("Settings offers two recap languages", choices and #choices, 2)
    if choices then
        check("the default is ticked", choices[1].checked_func(), true)
        choices[2].callback()
        check("Always English can be chosen", p:getRecapLanguage(), "english")
        check("and is ticked", choices[2].checked_func(), true)
    end
    check("an unknown setting is refused", p:setRecapLanguage("klingon"), false)
end
