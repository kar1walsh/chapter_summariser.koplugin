-- Chapter Summariser: shared settings and small text helpers.
-- Everything here is local work only; nothing in this file contacts Gemini.

local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")

-- Gemini 3.5 Flash-Lite accepts up to 1,048,576 input tokens. We estimate locally
-- and conservatively (bytes / 2) to avoid an extra countTokens API call.
-- Single requests use up to 900,000 estimated input tokens, leaving a large
-- margin for tokenizer differences and prompt overhead. Only larger chapters
-- are split automatically without an extra confirmation prompt.
local MODEL_INPUT_TOKEN_LIMIT = 1048576
local SINGLE_REQUEST_ESTIMATE_LIMIT = math.floor(MODEL_INPUT_TOKEN_LIMIT * 0.86)
local CHUNK_TARGET_BYTES = 1300000
local PROMPT_VERSION = "source-faithful-recap-v4"
local MAX_CACHED_SUMMARIES = 200
local MEMORY_VERSION = 1
-- Keep each request comfortably below the model context ceiling. The estimate
-- is local (bytes / 2), not a tokenizer and not an additional API request.
local MEMORY_BATCH_MAX_BYTES = 1400000
local MEMORY_SECTION_BYTES = 600000
local MEMORY_UPDATE_PROMPT_VERSION = "book-memory-v1"

local function showMessage(text)
    UIManager:show(InfoMessage:new{ text = text })
end

local function trimText(text)
    if type(text) ~= "string" then return "" end
    text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
    text = text:gsub("\n[ \t]+\n", "\n\n")
    text = text:gsub("\n\n\n+", "\n\n")
    return text:match("^%s*(.-)%s*$") or ""
end

local function hasExtension(path, ext)
    return type(path) == "string" and path:lower():match("%." .. ext .. "$") ~= nil
end

local function fingerprintText(text)
    -- Deterministic local fingerprint. Book text itself is never stored in the cache.
    text = tostring(text or "")
    local hash = 5381
    for i = 1, #text do
        hash = (hash * 33 + text:byte(i)) % 2147483647
    end
    return tostring(#text) .. ":" .. tostring(hash)
end

local function lowerTrim(value)
    return trimText(tostring(value or "")):lower()
end

local function formatSummaryForReader(text)
    if type(text) ~= "string" then return "" end
    text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
    local lines = {}
    for line in (text .. "\n"):gmatch("(.-)\n") do
        line = line:gsub("^%s*#+%s*", "")
        line = line:gsub("%*%*(.-)%*%*", "%1")
        line = line:gsub("__(.-)__", "%1")
        line = line:gsub("%*(.-)%*", "%1")
        line = line:gsub("^(%s*)%*%s+", "%1• ")
        if not line:match("^%s*[-*_][%s%-*_]*$") then
            lines[#lines + 1] = line
        end
    end
    text = table.concat(lines, "\n")
    text = text:gsub("\n[ \t]+\n", "\n\n")
    text = text:gsub("\n\n\n+", "\n\n")
    return trimText(text)
end

local function compactQuickNote(text)
    text = formatSummaryForReader(text)
    if text == "" then return "" end
    text = text:gsub("%s+", " ")

    local sentences = {}
    for sentence in text:gmatch("([^%.!?]+[%.!?]?)") do
        sentence = trimText(sentence)
        if sentence ~= "" then sentences[#sentences + 1] = sentence end
    end
    if #sentences == 0 then sentences[1] = text end

    local chosen = {}
    local word_count = 0
    local max_words = 55
    for _, sentence in ipairs(sentences) do
        local words = {}
        for word in sentence:gmatch("%S+") do words[#words + 1] = word end
        if word_count + #words <= max_words then
            chosen[#chosen + 1] = sentence
            word_count = word_count + #words
        elseif word_count == 0 then
            for i = 1, math.min(max_words, #words) do
                chosen[#chosen + 1] = words[i]
            end
            chosen[#chosen + 1] = "…"
            break
        else
            break
        end
    end
    return table.concat(chosen, " ")
end

local function estimateInputTokens(text)
    -- Intentionally conservative rough estimate; not a tokenizer. No API call.
    return math.ceil(#text / 2)
end

local function findSafeChunkEnd(text, start_pos, max_bytes)
    local desired = math.min(#text, start_pos + max_bytes - 1)
    if desired >= #text then return #text end

    -- Prefer a paragraph boundary in the latter 80% of the target window.
    local floor_pos = start_pos + math.floor(max_bytes * 0.80)
    local search_from = math.max(start_pos, floor_pos)
    local segment = text:sub(search_from, desired)
    local last_paragraph_end = nil
    local scan_from = 1
    while true do
        local found = segment:find("\n\n", scan_from, true)
        if not found then break end
        last_paragraph_end = found + 1
        scan_from = found + 2
    end
    if last_paragraph_end then
        return search_from + last_paragraph_end - 1
    end

    -- Otherwise split on whitespace so we do not break UTF-8 characters.
    segment = text:sub(floor_pos, desired)
    local last_space = nil
    for pos = 1, #segment do
        local ch = segment:sub(pos, pos)
        if ch:match("%s") then last_space = pos end
    end
    if last_space then return floor_pos + last_space - 1 end

    -- Pathological long unbroken text: retreat to a UTF-8 codepoint boundary.
    local end_pos = desired
    while end_pos > start_pos do
        local next_byte = text:byte(end_pos + 1)
        if not next_byte or next_byte < 128 or next_byte >= 192 then break end
        end_pos = end_pos - 1
    end
    return end_pos
end

-- Split text into consecutive sections of at most max_bytes, breaking at a
-- paragraph or word boundary where possible. Whitespace between sections is
-- dropped. With skip_blank, whitespace-only sections are left out.
-- Returns nil if the text cannot be divided safely.
local function splitIntoSections(text, max_bytes, skip_blank)
    local sections = {}
    local start_pos = 1
    while start_pos <= #text do
        local end_pos = findSafeChunkEnd(text, start_pos, max_bytes)
        if end_pos < start_pos then return nil end
        local section = text:sub(start_pos, end_pos)
        if not skip_blank or trimText(section) ~= "" then sections[#sections + 1] = section end
        start_pos = end_pos + 1
        while start_pos <= #text and text:sub(start_pos, start_pos):match("%s") do
            start_pos = start_pos + 1
        end
    end
    return sections
end

local function memoryResponseUnitId(unit_id)
    -- Prefix the opaque response key so the model cannot mistake a bare
    -- global unit number for the book's chapter number.
    return "unit_" .. tostring(unit_id)
end

return {
    MODEL_INPUT_TOKEN_LIMIT = MODEL_INPUT_TOKEN_LIMIT,
    SINGLE_REQUEST_ESTIMATE_LIMIT = SINGLE_REQUEST_ESTIMATE_LIMIT,
    CHUNK_TARGET_BYTES = CHUNK_TARGET_BYTES,
    PROMPT_VERSION = PROMPT_VERSION,
    MAX_CACHED_SUMMARIES = MAX_CACHED_SUMMARIES,
    MEMORY_VERSION = MEMORY_VERSION,
    MEMORY_BATCH_MAX_BYTES = MEMORY_BATCH_MAX_BYTES,
    MEMORY_SECTION_BYTES = MEMORY_SECTION_BYTES,
    MEMORY_UPDATE_PROMPT_VERSION = MEMORY_UPDATE_PROMPT_VERSION,
    showMessage = showMessage,
    trimText = trimText,
    hasExtension = hasExtension,
    fingerprintText = fingerprintText,
    lowerTrim = lowerTrim,
    formatSummaryForReader = formatSummaryForReader,
    compactQuickNote = compactQuickNote,
    estimateInputTokens = estimateInputTokens,
    findSafeChunkEnd = findSafeChunkEnd,
    splitIntoSections = splitIntoSections,
    memoryResponseUnitId = memoryResponseUnitId,
}
