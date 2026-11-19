-- Run getStoryEntries over every saved TOC layout and flag results that look wrong.
-- Globals in: PLUGIN_MAIN, TOC_JSON. Out: REPORT (list of {book, toc_count, chapters, first, last, flags}).
local json = require("json")
local Plugin = dofile(PLUGIN_MAIN)
local p = Plugin:new{ ui = { menu = { registerToMainMenu = function() end } } }
local books = json.decode(io.open(TOC_JSON):read("*a"))
local names = {}
for name in pairs(books) do names[#names + 1] = name end
table.sort(names)

local function looksNumbered(title)
    local t = (title or ""):lower():gsub("^%s+", "")
    return t:match("^%d+$") or t:match("^chapter%s") or t:match("^[ivxlc]+%.?$")
end

REPORT = {}
for _, name in ipairs(names) do
    local book = books[name]
    local toc = {}
    for i, e in ipairs(book.toc) do
        toc[i] = { title = e.title, depth = e.depth, xpointer = "xp:" .. i, original_index = i }
    end
    local chapters = (#toc > 0) and p:getStoryEntries(toc) or {}
    local numbered_total, numbered_chosen, chosen = 0, 0, {}
    for _, c in ipairs(chapters) do chosen[c.original_index] = true end
    for i, e in ipairs(toc) do
        if looksNumbered(e.title) then
            numbered_total = numbered_total + 1
            if chosen[i] then numbered_chosen = numbered_chosen + 1 end
        end
    end
    local flags = {}
    if #toc == 0 then flags[#flags + 1] = "no TOC" end
    if #toc > 0 and #chapters == 0 then flags[#flags + 1] = "NO CHAPTERS FOUND" end
    if #toc >= 8 and #chapters > 0 and #chapters <= 2 then flags[#flags + 1] = "only " .. #chapters .. " chapter(s)" end
    if numbered_total >= 5 and numbered_chosen < numbered_total * 0.8 then
        flags[#flags + 1] = string.format("misses numbered entries (%d of %d used)", numbered_chosen, numbered_total)
    end
    REPORT[#REPORT + 1] = {
        book = name, toc_count = #toc, chapters = #chapters,
        first = chapters[1] and chapters[1].title or "", last = chapters[#chapters] and chapters[#chapters].title or "",
        flags = table.concat(flags, "; "),
    }
end
