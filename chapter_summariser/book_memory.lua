-- Chapter Summariser: Book Memory (spoiler-safe chronological story memory).
-- SPOILER-CRITICAL: chapters are always processed one at a time, in order.
-- A request for one chapter must never contain text from a later chapter.

local ConfirmBox = require("ui/widget/confirmbox")
local JSON = require("json")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")
local common = require("chapter_summariser/common")
local showMessage = common.showMessage
local trimText = common.trimText
local fingerprintText = common.fingerprintText
local formatSummaryForReader = common.formatSummaryForReader
local compactQuickNote = common.compactQuickNote
local splitIntoSections = common.splitIntoSections
local memoryResponseUnitId = common.memoryResponseUnitId
local MEMORY_BATCH_MAX_BYTES = common.MEMORY_BATCH_MAX_BYTES
local MEMORY_SECTION_BYTES = common.MEMORY_SECTION_BYTES

local M = {}

-- Above this many requests the reader is asked before anything is sent.
local BIG_CATCH_UP = 5

local function jsonDecodeObject(text)
    if type(text) ~= "string" then return nil end
    text = trimText(text)
    text = text:gsub("^```[%w_-]*%s*", ""):gsub("%s*```$", "")
    if text:sub(1, 3) == "\239\187\191" then text = text:sub(4) end

    local function try_decode(candidate)
        local ok, decoded = pcall(JSON.decode, candidate)
        if ok and type(decoded) == "table" then return decoded end
        return nil
    end

    local decoded = try_decode(text)
    if decoded then return decoded end

    -- Be tolerant of a model that adds a short sentence or a code fence around
    -- an otherwise valid JSON object. Extract the first balanced object while
    -- respecting quoted strings and escaped braces; this is local parsing only
    -- and never causes another API request.
    local start_pos = text:find("{", 1, true)
    if not start_pos then return nil end
    local depth, in_string, escaped = 0, false, false
    for pos = start_pos, #text do
        local ch = text:sub(pos, pos)
        if in_string then
            if escaped then
                escaped = false
            elseif ch == "\\" then
                escaped = true
            elseif ch == '"' then
                in_string = false
            end
        else
            if ch == '"' then
                in_string = true
            elseif ch == "{" then
                depth = depth + 1
            elseif ch == "}" then
                depth = depth - 1
                if depth == 0 then
                    decoded = try_decode(text:sub(start_pos, pos))
                    if decoded then return decoded end
                    return nil
                end
            end
        end
    end
    return nil
end

function M:parseMemoryBatchResponse(response_text, units, needs_target_summary)
    local decoded = jsonDecodeObject(response_text)
    if not decoded or type(decoded.memory_updates) ~= "table" then
        return nil, _("Gemini's reply couldn't be read, so nothing from it was saved.")
    end
    local by_id = {}
    for unused, item in ipairs(decoded.memory_updates) do
        if type(item) == "table" and type(item.memory_update) == "string" then
            local response_id = item.unit_id
            -- Accept the new prefixed key. Also tolerate a numeric legacy-style
            -- echo from the model, while still matching it to the exact unit.
            if type(response_id) == "number" and response_id >= 0 and response_id % 1 == 0 then
                response_id = memoryResponseUnitId(response_id)
            end
            if type(response_id) == "string" and response_id:match("^unit_%d+$") then
                by_id[response_id] = {
                    memory_update = trimText(item.memory_update),
                    quick_note = type(item.quick_note) == "string" and trimText(item.quick_note) or nil,
                }
            end
        end
    end
    local updates = {}
    for unit_pos, unit in ipairs(units) do
        local item = by_id[memoryResponseUnitId(unit_pos)]
        if not item or item.memory_update == "" then
            return {
                memory_updates = updates,
                error = _("Gemini left out part of the chapter. The complete parts are kept."),
            }
        end
        updates[#updates + 1] = {
            unit_id = unit.unit_id,
            chapter_index = unit.chapter_index,
            chapter_title = unit.chapter_title,
            section_index = unit.section_index,
            section_count = unit.section_count,
            memory_update = item.memory_update,
            quick_note = unit.section_index == unit.section_count and item.quick_note or nil,
            source_kind = unit.source_kind or "chapter_text",
        }
    end
    local target_summary = decoded.target_summary
    if needs_target_summary then
        if type(target_summary) ~= "string" or trimText(target_summary) == "" then
            return {
                memory_updates = updates,
                error = _("Gemini didn't return the recap. The story memory is kept."),
            }
        end
        target_summary = trimText(target_summary)
    else
        target_summary = nil
    end
    return { memory_updates = updates, target_summary = target_summary }
end

function M:buildMemoryPlan(doc, toc, story_entries, target_index, target_text)
    local book_key, record = self:getBookMemoryRecord(doc, toc)
    local first_missing = target_index
    for i = 1, target_index - 1 do
        if not self:getValidMemoryChapter(record, i, story_entries[i]) then
            first_missing = i
            break
        end
    end

    local prior_memory = self:getContiguousMemory(record, story_entries, first_missing)
    local chapter_meta = {}
    local steps = {}
    local next_unit_id = 0

    local prior_bytes = 0
    for unused, item in ipairs(prior_memory) do
        prior_bytes = prior_bytes + #(item.memory_update or "")
    end
    local batch_limit = math.max(250000, MEMORY_BATCH_MAX_BYTES - math.min(prior_bytes, 300000))

    local function appendChapterBatches(chapter_units)
        -- Never put different chapters in the same Gemini request. Otherwise
        -- the model could see Chapter 12 while writing Chapter 10's memory.
        local current_batch, current_bytes = {}, 0
        for unused, unit in ipairs(chapter_units) do
            local unit_bytes = #unit.text
            if #current_batch > 0 and current_bytes + unit_bytes > batch_limit then
                steps[#steps + 1] = { kind = "request", units = current_batch }
                current_batch, current_bytes = {}, 0
            end
            current_batch[#current_batch + 1] = unit
            current_bytes = current_bytes + unit_bytes
        end
        if #current_batch > 0 then
            steps[#steps + 1] = { kind = "request", units = current_batch }
        end
    end

    for chapter_index = first_missing, target_index do
        local story_entry = story_entries[chapter_index]
        local chapter_text
        local source_fingerprint
        local source_kind = "chapter_text"
        local cached_recap = nil

        if chapter_index == target_index then
            -- The selected chapter always uses its actual extracted EPUB text.
            chapter_text = target_text
            source_fingerprint = fingerprintText(target_text)
        else
            local end_xpointer = self:findStoryEndBoundary(doc, story_entries, chapter_index)
            local extraction_error
            local original_text
            original_text, extraction_error = self:extractChapterText(doc, toc[story_entry.toc_index], end_xpointer)
            if not original_text then
                return nil, _("Couldn't safely extract ") .. story_entry.title .. _(" while preparing the spoiler-safe memory. Nothing was sent. ") .. tostring(extraction_error)
            end
            source_fingerprint = fingerprintText(original_text)

            -- An exact saved recap can seed Book Memory locally. This saves a
            -- generation request and is safe because the recap was created
            -- from this chapter's own text and its source fingerprint matches.
            local old_cache_key = self:getCacheKey(doc, toc[story_entry.toc_index])
            local cached = self.summary_cache and self.summary_cache[old_cache_key]
            if type(cached) == "table" and type(cached.summary) == "string"
                    and cached.summary ~= "" and cached.source_fingerprint == source_fingerprint then
                cached_recap = formatSummaryForReader(cached.summary)
            else
                chapter_text = original_text
            end
        end

        if cached_recap and cached_recap ~= "" then
            chapter_meta[chapter_index] = {
                title = story_entry.title,
                xpointer = story_entry.xpointer,
                source_fingerprint = source_fingerprint,
                section_count = 1,
                source_kind = "saved_recap",
            }
            -- No Gemini request is needed to turn a previously generated,
            -- chapter-only recap into a Book Memory entry.
            steps[#steps + 1] = {
                kind = "local",
                chapter_index = chapter_index,
                chapter_title = story_entry.title,
                memory_update = cached_recap,
            }
        else
            if type(chapter_text) ~= "string" or trimText(chapter_text) == "" then
                return nil, _("No readable text was found for ") .. story_entry.title .. _(". Nothing was sent.")
            end

            local section_ranges = splitIntoSections(chapter_text, MEMORY_SECTION_BYTES, false)
            if not section_ranges then
                return nil, _("Could not divide ") .. story_entry.title .. _(" safely. Nothing was sent.")
            end

            chapter_meta[chapter_index] = {
                title = story_entry.title,
                xpointer = story_entry.xpointer,
                source_fingerprint = source_fingerprint,
                section_count = #section_ranges,
                source_kind = source_kind,
            }

            local chapter_units = {}
            for section_index, section_text in ipairs(section_ranges) do
                next_unit_id = next_unit_id + 1
                chapter_units[#chapter_units + 1] = {
                    unit_id = next_unit_id,
                    chapter_index = chapter_index,
                    chapter_title = story_entry.title,
                    section_index = section_index,
                    section_count = #section_ranges,
                    source_kind = source_kind,
                    text = section_text,
                }
            end
            appendChapterBatches(chapter_units)
        end
    end

    return {
        book_key = book_key,
        first_missing = first_missing,
        target_index = target_index,
        target_entry = story_entries[target_index],
        prior_memory = prior_memory,
        chapter_meta = chapter_meta,
        steps = steps,
        source_fingerprint = chapter_meta[target_index].source_fingerprint,
    }
end

-- One Gemini request of a catch-up. Runs in the background, so it changes
-- nothing itself: it returns the new memory for the caller to keep.
function M:processMemoryStep(api_key, plan, step, working_memory)
    local prompt, needs_target_summary = self:buildMemoryBatchPrompt(
        working_memory, step.units, plan.target_index)
    if not prompt then
        return { ok = false, error = tostring(needs_target_summary) }
    end
    local response_text, request_error, metadata = self:callGemini(api_key, prompt)
    if not response_text then
        return { ok = false, error = tostring(request_error or "Gemini did not return a response.") }
    end
    if metadata and metadata.partial then
        return { ok = false, error = tostring(request_error or _("Gemini returned an incomplete response. No memory was saved for that response.")) }
    end
    local parsed, parse_error = self:parseMemoryBatchResponse(response_text, step.units, needs_target_summary)
    if not parsed then
        return { ok = false, error = tostring(parse_error) }
    end
    return {
        ok = parsed.error == nil,
        error = parsed.error,
        memory_updates = parsed.memory_updates,
        target_summary = parsed.target_summary,
    }
end

-- Works through the plan one request at a time, saving Book Memory after each,
-- so cancelling or a failure never loses finished chapters.
-- Returns completed (false if the reader cancelled) and a result table.
function M:runMemoryPlan(api_key, plan, background)
    local working_memory = {}
    for unused, item in ipairs(plan.prior_memory or {}) do
        working_memory[#working_memory + 1] = item
    end
    local completed_updates = {}
    local target_summary = nil
    local request_count, request_number = 0, 0
    for unused, step in ipairs(plan.steps or {}) do
        if step.kind == "request" then request_count = request_count + 1 end
    end

    local function keep(update)
        completed_updates[#completed_updates + 1] = update
        working_memory[#working_memory + 1] = {
            chapter_index = update.chapter_index,
            chapter_title = update.chapter_title,
            section_index = update.section_index,
            section_count = update.section_count,
            memory_update = update.memory_update,
            quick_note = update.quick_note,
            complete = update.section_index == update.section_count,
            source_kind = update.source_kind,
        }
    end

    for unused, step in ipairs(plan.steps or {}) do
        if step.kind == "local" then
            -- Reuse an exact saved recap from this chapter as local story memory.
            -- It was generated from that chapter alone, so no future chapter is
            -- exposed and no additional API request is spent.
            keep({
                unit_id = 0,
                chapter_index = step.chapter_index,
                chapter_title = step.chapter_title,
                section_index = 1,
                section_count = 1,
                memory_update = step.memory_update,
                quick_note = compactQuickNote(step.memory_update),
                source_kind = "saved_recap",
            })
        elseif step.kind == "request" then
            request_number = request_number + 1
            local progress = _("Generating recap…")
            if request_count > 1 then
                progress = progress .. " (" .. request_number .. _(" of ") .. request_count .. ")\n"
                    .. _("Tap to stop. Finished chapters are kept.")
            end
            local completed, result = background(progress, function()
                return self:processMemoryStep(api_key, plan, step, working_memory)
            end, request_count > 1 and (request_number .. _(" of ") .. request_count) or nil)
            if not completed then
                self:applyMemoryUpdates(plan, completed_updates)
                return false, { memory_updates = completed_updates }
            end
            if type(result) ~= "table" then
                result = { ok = false, error = _("The summary task returned an unexpected result. No retry was made.") }
            end
            for unused_update, update in ipairs(result.memory_updates or {}) do keep(update) end
            if not result.ok then
                return true, { ok = false, error = tostring(result.error), memory_updates = completed_updates }
            end
            -- After the last request the caller saves everything.
            if request_number < request_count then self:applyMemoryUpdates(plan, completed_updates) end
            if result.target_summary then target_summary = result.target_summary end
        end
    end

    if type(target_summary) ~= "string" or target_summary == "" then
        return true, { ok = false, error = _("Gemini didn't return the recap. The story memory is kept."), memory_updates = completed_updates }
    end
    return true, { ok = true, summary = target_summary, memory_updates = completed_updates }
end

-- What to say after the reader cancels a catch-up.
local function stoppedMessage(result)
    local done, count = {}, 0
    for unused, update in ipairs(result and result.memory_updates or {}) do
        if update.section_index == update.section_count and not done[update.chapter_index] then
            done[update.chapter_index] = true
            count = count + 1
        end
    end
    if count == 0 then
        return _("Stopped. Google may still have received the request.")
    end
    local chapters = count == 1 and _("1 earlier chapter") or (count .. _(" earlier chapters"))
    return _("Stopped. Story memory for ") .. chapters
        .. _(" was saved, so it won't be done again. Google may already have received the last request.")
end

function M:runMemoryAwareGeneration(api_key, chapter_title, book_title, plan, cache_key)
    self:runGeminiTask{
        label = chapter_title,
        log_label = "Book Memory subprocess",
        start_failed = _("KOReader could not start the summary task. No retry was made. Details: "),
        interrupted = stoppedMessage,
        run = function(background)
            return self:runMemoryPlan(api_key, plan, background)
        end,
        on_done = function(result)
            self:finishMemoryAwareGeneration(result, chapter_title, book_title, plan, cache_key)
        end,
    }
end

function M:finishMemoryAwareGeneration(result, chapter_title, book_title, plan, cache_key)
    if type(result) ~= "table" then
        showMessage(_("The summary task returned an unexpected result. No retry was made."))
        return
    end

    -- Save whatever Book Memory was completed, even if the recap itself failed.
    local memory_saved = true
    if type(result.memory_updates) == "table" and #result.memory_updates > 0 then
        local ok_save, save_error = self:applyMemoryUpdates(plan, result.memory_updates)
        memory_saved = ok_save == true
        if not memory_saved then
            logger.warn("ChapterSummariser: Book Memory save failed:", tostring(save_error))
        end
    end

    if result.ok == true and type(result.summary) == "string" and result.summary ~= "" then
        local saved, save_error = self:saveSummaryToCache(
            cache_key, result.summary, chapter_title, book_title, plan.source_fingerprint)
        if not saved then
            logger.warn("ChapterSummariser: recap cache save failed:", tostring(save_error))
            showMessage(_("The recap was generated, but KOReader could not save it locally: ") .. tostring(save_error))
        elseif not memory_saved then
            showMessage(_("The recap was saved, but Book Memory could not be saved. You can still read the recap."))
        end
        self:presentRecap(function(plugin, same_book)
            plugin:displaySummary(chapter_title, book_title, result.summary, false,
                same_book and plan.target_entry or nil)
        end)
        return
    end

    local detail = tostring(result.error or _("Gemini did not return a chapter recap."))
    local touched = type(result.memory_updates) == "table" and #result.memory_updates or 0
    if touched > 0 then
        detail = _("Some earlier chapter memory was saved, but the selected recap did not finish. ") .. detail
    end
    showMessage(detail)
end

function M:startMemoryAwareSummary(doc, toc, story_entries, target_index, entry, text, cache_key)
    local api_key = self:requireAPIKey()
    if not api_key then return end
    if self:isGeminiBusy() then return end

    local plan, err
    plan, err = self:buildMemoryPlan(doc, toc, story_entries, target_index, text)
    if not plan then
        showMessage(tostring(err or _("Could not prepare spoiler-safe story memory. Nothing was sent.")))
        return
    end
    local function start()
        self:runMemoryAwareGeneration(api_key, entry.title, self:getBookTitle(doc), plan, self:getCacheKey(doc, entry))
    end
    local request_count = 0
    for unused, step in ipairs(plan.steps) do
        if step.kind == "request" then request_count = request_count + 1 end
    end
    if request_count <= BIG_CATCH_UP then
        start()
        return
    end
    UIManager:show(ConfirmBox:new{
        text = _("This recap needs ") .. request_count
            .. _(" Gemini requests, to catch up on earlier chapters first.\n\nIf you stop, finished chapters are kept."),
        ok_text = _("Start"),
        ok_callback = start,
    })
end

return M
