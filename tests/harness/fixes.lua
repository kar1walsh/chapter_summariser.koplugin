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
