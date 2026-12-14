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
