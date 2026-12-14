-- Chapter Summariser: everything saved on the device.
-- Settings (API key, summary length), saved recaps, and Book Memory records.
-- File names and record formats are unchanged from v2.0.0 so existing data keeps working.

local logger = require("logger")
local _ = require("gettext")
local common = require("chapter_summariser/common")
local showMessage = common.showMessage
local trimText = common.trimText
local fingerprintText = common.fingerprintText
local compactQuickNote = common.compactQuickNote
local PROMPT_VERSION = common.PROMPT_VERSION
local MAX_CACHED_SUMMARIES = common.MAX_CACHED_SUMMARIES
local MEMORY_VERSION = common.MEMORY_VERSION
local MEMORY_UPDATE_PROMPT_VERSION = common.MEMORY_UPDATE_PROMPT_VERSION

local M = {}

function M:getAPIKey()
    return trimText(self.settings:readSetting("gemini_api_key") or "")
end

-- Returns the API key, or tells the reader to add one and returns nil.
function M:requireAPIKey()
    local api_key = self:getAPIKey()
    if api_key == "" then
        showMessage(_("Add your API key in Chapter Summariser settings, then try again."))
        return nil
    end
    return api_key
end

-- The book's display title, then its file path, then the fallback text.
function M:getBookTitle(doc, fallback)
    return (self.ui and self.ui.doc_props and self.ui.doc_props.display_title)
        or (doc and doc.file) or fallback or _("this book")
end

function M:getDetailedSummaryLength()
    local value = self.settings:readSetting("detailed_summary_length") or "standard"
    if value ~= "short" and value ~= "standard" and value ~= "extended" then
        return "standard"
    end
    return value
end

function M:setDetailedSummaryLength(value)
    if value ~= "short" and value ~= "standard" and value ~= "extended" then
        return false
    end
    local ok, err = pcall(function()
        self.settings:saveSetting("detailed_summary_length", value)
        self.settings:flush()
    end)
    if not ok then
        logger.warn("ChapterSummariser: could not save detailed summary length:", tostring(err))
        showMessage(_("Could not save the summary length setting. Your previous setting was kept."))
        return false
    end
    return true
end

-- "book" (the default) writes in the book's language; "english" always in English.
function M:getRecapLanguage()
    if self.settings:readSetting("recap_language") == "english" then return "english" end
    return "book"
end

function M:setRecapLanguage(value)
    if value ~= "book" and value ~= "english" then return false end
    local ok, err = pcall(function()
        self.settings:saveSetting("recap_language", value)
        self.settings:flush()
    end)
    if not ok then
        logger.warn("ChapterSummariser: could not save recap language:", tostring(err))
        showMessage(_("Could not save the recap language setting. Your previous setting was kept."))
        return false
    end
    return true
end

function M:getCacheKey(doc, entry)
    local book_id = tostring((doc and doc.file)
        or (self.ui and self.ui.doc_props and self.ui.doc_props.display_title)
        or "unknown-book")
    return book_id .. "\30" .. tostring(entry.title or "") .. "\30" .. tostring(entry.xpointer or "")
end

function M:getCachedSummary(cache_key, source_fingerprint)
    local item = self.summary_cache and self.summary_cache[cache_key]
    if type(item) ~= "table" then return nil end
    -- A prompt upgrade does not invalidate an already-saved recap. Keep it
    -- available offline; the reader can explicitly choose “Generate a fresh recap”
    -- to replace it with the current prompt style. Only changed source text makes
    -- a cache entry stale.
    if item.source_fingerprint ~= source_fingerprint
            or type(item.summary) ~= "string" or item.summary == "" then
        return nil
    end
    return item
end

function M:hasSavedSummary(cache_key)
    local item = self.summary_cache and self.summary_cache[cache_key]
    return type(item) == "table"
        and type(item.summary) == "string" and item.summary ~= ""
end

-- Returns true once the recap is gone (or was never saved).
function M:removeCachedSummary(cache_key)
    if not self.summary_cache or not self.summary_cache[cache_key] then return true end
    self.summary_cache[cache_key] = nil
    local ok, err = pcall(function()
        self.cache_settings:saveSetting("summaries", self.summary_cache)
        self.cache_settings:flush()
    end)
    if not ok then
        logger.warn("ChapterSummariser: could not remove saved summary:", tostring(err))
    end
    return ok
end

function M:saveSummaryToCache(cache_key, summary, chapter_title, book_title, source_fingerprint)
    if type(cache_key) ~= "string" or cache_key == "" or type(summary) ~= "string" or summary == "" then
        return false, "Missing cache key or summary"
    end
    self.summary_cache = self.summary_cache or {}
    self.summary_cache[cache_key] = {
        summary = summary,
        chapter_title = chapter_title,
        book_title = book_title,
        source_fingerprint = source_fingerprint,
        prompt_version = PROMPT_VERSION,
        model = self.model,
        saved_at = os.time(),
    }

    -- Keep the local cache bounded so its settings file cannot grow without limit.
    local records = {}
    for key, value in pairs(self.summary_cache) do
        if type(value) == "table" then
            records[#records + 1] = { key = key, saved_at = tonumber(value.saved_at) or 0 }
        else
            self.summary_cache[key] = nil
        end
    end
    if #records > MAX_CACHED_SUMMARIES then
        table.sort(records, function(a, b) return a.saved_at < b.saved_at end)
        for i = 1, #records - MAX_CACHED_SUMMARIES do
            self.summary_cache[records[i].key] = nil
        end
    end

    local ok, err = pcall(function()
        self.cache_settings:saveSetting("summaries", self.summary_cache)
        self.cache_settings:flush()
    end)
    if not ok then
        logger.warn("ChapterSummariser: could not save local summary:", tostring(err))
        return false, tostring(err)
    end
    return true
end

function M:getBookMemoryIdentity(doc, toc)
    local path = tostring((doc and doc.file)
        or (self.ui and self.ui.doc_props and self.ui.doc_props.display_title)
        or "unknown-book")
    local toc_parts = {}
    for unused, entry in ipairs(toc or {}) do
        toc_parts[#toc_parts + 1] = table.concat({
            tostring(entry.title or ""), tostring(entry.xpointer or ""), tostring(entry.depth or 1),
        }, "	")
    end

    local file_signature = ""
    local ok_lfs, lfs = pcall(require, "lfs")
    if ok_lfs and lfs and type(lfs.attributes) == "function" and doc and doc.file then
        local ok_attr, attr = pcall(lfs.attributes, doc.file)
        if ok_attr and type(attr) == "table" then
            file_signature = tostring(attr.size or "") .. ":" .. tostring(attr.modification or "")
        end
    end
    local signature = fingerprintText(path .. "\31" .. file_signature .. "\31" .. table.concat(toc_parts, "\30"))
    return fingerprintText(path), signature, path
end

function M:saveBookMemories()
    local ok, err = pcall(function()
        self.memory_settings:saveSetting("books", self.book_memories or {})
        self.memory_settings:flush()
    end)
    if not ok then
        logger.warn("ChapterSummariser: could not save Book Memory:", tostring(err))
        return false, tostring(err)
    end
    return true
end

-- The book file (or its table of contents) is not the one the memory was made
-- from. A note is reused only for a chapter whose text is exactly the same, at
-- whatever position it now has. The others are set aside, not deleted, so they
-- come back if the earlier file or table of contents does.
function M:rematchBookMemory(doc, toc, record)
    local pool, waiting = {}, 0
    for unused, set in ipairs({ record.parked or {}, record.chapters or {} }) do
        for unused_key, item in pairs(set) do
            local fingerprint = type(item) == "table" and item.source_fingerprint
            if fingerprint then
                if not pool[fingerprint] then waiting = waiting + 1 end
                pool[fingerprint] = item
            end
        end
    end

    local chapters = {}
    local story_entries = waiting > 0 and self:getStoryEntries(toc) or {}
    for index, story_entry in ipairs(story_entries) do
        if waiting == 0 then break end
        local ends = { (self:findStoryEndBoundary(doc, story_entries, index)) }
        -- Older versions read the last chapter through to the end of the file.
        if story_entry.back_pages_xpointer then ends[2] = (self:findStoryEndBoundary(doc, nil, 0)) end
        for unused, end_xpointer in ipairs(ends) do
            local text = self:extractChapterText(doc, toc[story_entry.toc_index], end_xpointer)
            local fingerprint = text and fingerprintText(text)
            local item = fingerprint and pool[fingerprint]
            if item then
                item.chapter_index, item.title, item.xpointer = index, story_entry.title, story_entry.xpointer
                chapters[tostring(index)] = item
                pool[fingerprint] = nil
                waiting = waiting - 1
                break
            end
        end
    end
    record.chapters, record.parked = chapters, pool
end

-- The saved memory for this book, brought up to date with the file, or nil.
function M:findBookMemoryRecord(doc, toc)
    local book_key, signature = self:getBookMemoryIdentity(doc, toc)
    local record = self.book_memories and self.book_memories[book_key]
    if type(record) ~= "table" or record.version ~= MEMORY_VERSION then return nil, book_key, signature end
    if record.signature ~= signature then
        self:rematchBookMemory(doc, toc, record)
        record.signature = signature
        self:saveBookMemories()
    end
    return record, book_key, signature
end

function M:getBookMemoryRecord(doc, toc)
    self.book_memories = self.book_memories or {}
    local record, book_key, signature = self:findBookMemoryRecord(doc, toc)
    if not record then
        local unused_key, unused_signature, path = self:getBookMemoryIdentity(doc, toc)
        record = {
            version = MEMORY_VERSION,
            signature = signature,
            book_path = path,
            book_title = (self.ui and self.ui.doc_props and self.ui.doc_props.display_title) or path,
            chapters = {},
            updated_at = os.time(),
        }
        self.book_memories[book_key] = record
        self:saveBookMemories()
    elseif type(record.chapters) ~= "table" then
        record.chapters = {}
        self:saveBookMemories()
    end
    return book_key, record
end

function M:getValidMemoryChapter(record, story_index, story_entry)
    local item = record and record.chapters and record.chapters[tostring(story_index)]
    if type(item) ~= "table" or item.complete ~= true then return nil end
    if item.memory_prompt_version ~= MEMORY_UPDATE_PROMPT_VERSION then return nil end
    if item.title ~= story_entry.title or item.xpointer ~= story_entry.xpointer then return nil end
    if type(item.memory_update) ~= "string" or item.memory_update == "" then return nil end
    return item
end

function M:hasChapterMemory(record, story_index, story_entry)
    return self:getValidMemoryChapter(record, story_index, story_entry) ~= nil
end

function M:getPartialMemoryChapter(record, story_index, story_entry)
    local item = record and record.chapters and record.chapters[tostring(story_index)]
    if type(item) ~= "table" or item.complete == true then return nil end
    if item.title ~= story_entry.title or item.xpointer ~= story_entry.xpointer then return nil end
    if type(item.memory_update) ~= "string" or item.memory_update == "" then return nil end
    return item
end

function M:getContiguousMemory(record, story_entries, before_index)
    local result = {}
    for i = 1, before_index - 1 do
        local entry = story_entries[i]
        local stored = self:getValidMemoryChapter(record, i, entry)
        if not stored then break end
        result[#result + 1] = {
            chapter_index = i,
            chapter_title = stored.title,
            section_index = 1,
            section_count = 1,
            memory_update = stored.memory_update,
            complete = true,
        }
    end
    return result
end

function M:buildPriorBriefContext(record, story_entries, before_index)
    local notes = {}
    local total_bytes = 0
    local max_context_bytes = 12000
    for i = 1, math.max(0, (before_index or 1) - 1) do
        local story_entry = story_entries[i]
        if not story_entry then break end
        local stored = self:getValidMemoryChapter(record, i, story_entry)
        if not stored then
            -- Never leap over a missing earlier chapter and accidentally imply
            -- a complete story history when the chronological memory has a gap.
            break
        end
        local note = self:getQuickChapterNote(stored)
        if note ~= "" then
            notes[#notes + 1] = note -- Array order is chronological; do not expose internal chapter indexes as book labels.
            total_bytes = total_bytes + #notes[#notes]
        end
    end

    -- Preserve the most recent preceding context when a long book has many notes.
    while #notes > 0 and total_bytes > max_context_bytes do
        total_bytes = total_bytes - #notes[1]
        table.remove(notes, 1)
    end
    return table.concat(notes, "\n\n")
end

function M:getQuickChapterNote(stored)
    if type(stored) ~= "table" then return "" end
    local quick_note = trimText(stored.quick_note)
    if quick_note ~= "" then return quick_note end
    -- Older v0.5.0/v0.5.1 memory records have no quick_note field. Build a
    -- short local reminder from the existing chapter memory, with no API call.
    return compactQuickNote(stored.memory_update)
end

function M:applyMemoryUpdates(plan, updates)
    if type(updates) ~= "table" or #updates == 0 then return true end
    local by_chapter = {}
    for unused, update in ipairs(updates) do
        local index = tonumber(update.chapter_index)
        if index and type(update.memory_update) == "string" and update.memory_update ~= "" then
            by_chapter[index] = by_chapter[index] or { sections = {}, source_kind = update.source_kind or "chapter_text" }
            by_chapter[index].sections[tonumber(update.section_index) or 1] = update.memory_update
            if update.source_kind then by_chapter[index].source_kind = update.source_kind end
            if tonumber(update.section_index) == tonumber(update.section_count)
                    and type(update.quick_note) == "string" and update.quick_note ~= "" then
                by_chapter[index].quick_note = update.quick_note
            end
        end
    end

    local record = self.book_memories and self.book_memories[plan.book_key]
    if type(record) ~= "table" then
        return false, "Book Memory record is no longer available"
    end
    record.chapters = record.chapters or {}
    for chapter_index, grouped in pairs(by_chapter) do
        local meta = plan.chapter_meta[chapter_index]
        if meta then
            local notes, complete = {}, true
            for section_index = 1, meta.section_count do
                local note = grouped.sections[section_index]
                if not note or note == "" then
                    complete = false
                else
                    notes[#notes + 1] = note
                end
            end
            -- A half-finished redo must not replace a finished note on the same text.
            local old = record.chapters[tostring(chapter_index)]
            if not (not complete and old and old.complete and old.source_fingerprint == meta.source_fingerprint) then
            record.chapters[tostring(chapter_index)] = {
                chapter_index = chapter_index,
                title = meta.title,
                xpointer = meta.xpointer,
                source_fingerprint = meta.source_fingerprint,
                memory_update = table.concat(notes, "\n\n"),
                -- Gemini's own note is kept whole (the limit only catches a runaway one).
                quick_note = grouped.quick_note and compactQuickNote(grouped.quick_note, 90)
                    or compactQuickNote(table.concat(notes, "\n\n")),
                complete = complete,
                section_count = meta.section_count,
                saved_at = os.time(),
                memory_prompt_version = MEMORY_UPDATE_PROMPT_VERSION,
                source_kind = grouped.source_kind or meta.source_kind or "chapter_text",
            }
            end
        end
    end
    record.updated_at = os.time()
    return self:saveBookMemories()
end

return M
