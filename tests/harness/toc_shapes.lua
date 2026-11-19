-- Which TOC entries does getStoryEntries treat as story chapters, for several layouts?
local json = require("json")
local Plugin = dofile(PLUGIN_MAIN)
local p = Plugin:new{ ui = { menu = { registerToMainMenu = function() end } } }
local function toc(list)
    local t = {}
    for i, e in ipairs(list) do t[i] = { title = e[1], depth = e[2], xpointer = "xp:" .. i, original_index = i } end
    return t
end
local lonesome = {}
for _, e in ipairs(json.decode(io.open(HARNESS_DIR .. "/lonesome_toc.json"):read("*a"))) do lonesome[#lonesome + 1] = { e.title, e.depth } end
local shapes = {
    { "Lonesome Dove (real TOC)", lonesome },
    { "Explicit 'Chapter N'", { {"Cover",1},{"Chapter 1",1},{"Chapter 2",1},{"Epilogue",1},{"About the Author",1} } },
    { "Flat named chapters", { {"Cover",1},{"The Boy",1},{"The Road",1},{"The Sea",1},{"Acknowledgements",1} } },
    { "Parts + named chapters below, Prologue on top", { {"Prologue",1},{"Part One",1},{"The Boy",2},{"The Road",2},{"Part Two",1},{"The Sea",2},{"Epilogue",1} } },
    { "Parts + chapters at SAME level, one stray sub-entry", { {"Part One",1},{"The Boy",1},{"Map",2},{"The Road",1},{"Part Two",1},{"The Sea",1},{"The End",1} } },
    { "Named chapters with sub-sections", { {"The Boy",1},{"Morning",2},{"Evening",2},{"The Road",1},{"Night",2} } },
}
RESULT = {}
for _, s in ipairs(shapes) do
    local names = {}
    for _, e in ipairs(p:getStoryEntries(toc(s[2]))) do names[#names + 1] = e.title end
    local shown = #names > 8 and (table.concat({ unpack(names, 1, 4) }, ", ") .. ", … " .. names[#names] .. " (" .. #names .. " chapters)") or table.concat(names, ", ")
    RESULT[#RESULT + 1] = string.format("%-52s -> %s", s[1], shown == "" and "(none)" or shown)
end
