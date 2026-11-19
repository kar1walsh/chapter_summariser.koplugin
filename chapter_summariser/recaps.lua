-- Chapter Summariser: detailed chapter recaps and This Chapter So Far.

local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")
local common = require("chapter_summariser/common")
local showMessage = common.showMessage
local trimText = common.trimText
local fingerprintText = common.fingerprintText
local formatSummaryForReader = common.formatSummaryForReader
local estimateInputTokens = common.estimateInputTokens
local findSafeChunkEnd = common.findSafeChunkEnd
local SINGLE_REQUEST_ESTIMATE_LIMIT = common.SINGLE_REQUEST_ESTIMATE_LIMIT
local CHUNK_TARGET_BYTES = common.CHUNK_TARGET_BYTES
local MEMORY_VERSION = common.MEMORY_VERSION

local M = {}

function M:generateThisChapterSoFar(api_key, chapter_title, prior_context, chapter_text)
    local whole_prompt = self:buildThisChapterSoFarPrompt(chapter_title, prior_context, chapter_text)
    if estimateInputTokens(whole_prompt) <= SINGLE_REQUEST_ESTIMATE_LIMIT then
        local response, err, metadata = self:callGemini(api_key, whole_prompt)
        if not response then return nil, tostring(err or "Gemini did not return a response.") end
        if metadata and metadata.partial then
            return nil, tostring(err or _("Gemini returned an incomplete response. No retry was made."))
        end
        return trimText(response)
    end

    -- Only the already-read portion is chunked. Each request sees no text beyond
    -- the current-page cutoff; section notes are temporary in-memory data only.
    local chunks = {}
    local start_pos = 1
    while start_pos <= #chapter_text do
        local end_pos = findSafeChunkEnd(chapter_text, start_pos, CHUNK_TARGET_BYTES)
        if end_pos < start_pos then
            return nil, _("Could not divide the text read so far safely. Nothing was sent.")
        end
        local chunk = chapter_text:sub(start_pos, end_pos)
        if trimText(chunk) ~= "" then chunks[#chunks + 1] = chunk end
        start_pos = end_pos + 1
        while start_pos <= #chapter_text and chapter_text:sub(start_pos, start_pos):match("%s") do
            start_pos = start_pos + 1
        end
    end
    if #chunks < 2 then
        return nil, _("The current reading portion is too large for one safe request and could not be divided. Nothing was sent.")
    end

    local section_notes = {}
    for i, chunk in ipairs(chunks) do
        -- Keep only the most recent few section notes in each following request;
        -- the final merge still receives every section note in reading order.
        local recent_notes = {}
        local first_recent = math.max(1, #section_notes - 4)
        for note_index = first_recent, #section_notes do
            recent_notes[#recent_notes + 1] = section_notes[note_index]
        end
        local earlier = table.concat(recent_notes, "\n\n")
        local prompt = self:buildThisChapterSoFarSectionPrompt(
            chapter_title, prior_context, earlier, chunk, i, #chunks)
        local response, err, metadata = self:callGemini(api_key, prompt)
        if not response then
            return nil, _("Stopped after section ") .. tostring(i - 1) .. _(" of ") .. tostring(#chunks)
                .. _(". No retry was made. Earlier requests may already have used quota. Details: ") .. tostring(err)
        end
        if metadata and metadata.partial then
            return nil, _("Gemini returned an incomplete section. No retry was made. Earlier requests may already have used quota.")
        end
        section_notes[#section_notes + 1] = trimText(response)
    end

    local merge_prompt = self:buildThisChapterSoFarMergePrompt(chapter_title, prior_context, section_notes)
    local merged, err, metadata = self:callGemini(api_key, merge_prompt)
    if not merged then
        return nil, _("The read portion was noted, but the final recap could not be completed. No retry was made. Details: ") .. tostring(err)
    end
    if metadata and metadata.partial then
        return nil, _("Gemini returned an incomplete final recap. No retry was made.")
    end
    return trimText(merged)
end

function M:runThisChapterSoFar(api_key, chapter_title, position_label, prior_context, chapter_text)
    local NetworkMgr = require("ui/network/manager")
    local Trapper = require("ui/trapper")
    if self.request_in_progress then
        showMessage(_("A Gemini operation is already in progress. Please wait for it to finish."))
        return
    end
    self.request_in_progress = true

    NetworkMgr:runWhenOnline(function()
        Trapper:wrap(function()
            local trap_ok, completed, result = pcall(function()
                return Trapper:dismissableRunInSubprocess(function()
                    local child_ok, summary, err = xpcall(function()
                        return self:generateThisChapterSoFar(api_key, chapter_title, prior_context, chapter_text)
                    end, debug.traceback)
                    if not child_ok then
                        logger.warn("ChapterSummariser: This Chapter So Far subprocess exception:", tostring(summary))
                        return { ok = false, error = tostring(summary) }
                    end
                    if type(summary) ~= "string" or summary == "" then
                        return { ok = false, error = tostring(err or "Gemini returned an empty progress recap.") }
                    end
                    return { ok = true, summary = summary }
                end, _("Generating This Chapter So Far…"))
            end)

            self.request_in_progress = false
            if not trap_ok then
                showMessage(_("KOReader could not start This Chapter So Far. No retry was made. Details: ") .. tostring(completed))
                return
            end
            if not completed then
                showMessage(_("This Chapter So Far was interrupted. Google may already have received a request. Nothing was retried."))
                return
            end
            if type(result) ~= "table" or result.ok ~= true
                    or type(result.summary) ~= "string" or result.summary == "" then
                local detail = type(result) == "table" and result.error or nil
                showMessage(tostring(detail or _("Gemini did not return This Chapter So Far. No retry was made.")))
                return
            end

            -- This is intentionally ephemeral: no recap cache, Book Memory, or
            -- settings file is touched by this operation.
            local body = chapter_title .. "\n" .. position_label .. "\n\n" .. formatSummaryForReader(result.summary)
            UIManager:show(TextViewer:new{
                title = _("This Chapter So Far"),
                text = body,
            })
        end)
    end)
end

function M:openThisChapterSoFar(doc, toc, story_entries)
    local api_key = self:getAPIKey()
    if api_key == "" then
        showMessage(_("Add your API key in Chapter Summariser settings, then try again."))
        return
    end
    if self.request_in_progress then
        showMessage(_("A Gemini operation is already in progress. Please wait for it to finish."))
        return
    end

    local current_index, cutoff_xpointer, page_in_chapter, pages_in_chapter, position_error =
        self:getThisChapterSoFarPosition(doc, story_entries)
    if not current_index then
        showMessage(tostring(position_error or _("I couldn't determine your current chapter safely. Nothing was sent.")))
        return
    end

    local story_entry = story_entries[current_index]
    local chapter_text, extraction_error = self:extractChapterText(doc, story_entry, cutoff_xpointer)
    if not chapter_text then
        showMessage(tostring(extraction_error or _("I couldn't extract the text read so far. Nothing was sent.")))
        return
    end

    -- Read only existing notes from chapters before the current one. Do not
    -- backfill, consult the current chapter's full recap/memory, or save anything.
    local book_key, signature = self:getBookMemoryIdentity(doc, toc)
    local record = self.book_memories and self.book_memories[book_key]
    if type(record) ~= "table" or record.signature ~= signature or record.version ~= MEMORY_VERSION then
        record = nil
    end
    local prior_context = self:buildPriorBriefContext(record, story_entries, current_index)

    local position_label = _("Up to the current page")
    if page_in_chapter and pages_in_chapter then
        position_label = _("Page ") .. tostring(page_in_chapter) .. _(" of ") .. tostring(pages_in_chapter)
    elseif page_in_chapter then
        position_label = _("Page ") .. tostring(page_in_chapter) .. _(" in this chapter")
    end

    self:runThisChapterSoFar(api_key, story_entry.title, position_label, prior_context, chapter_text)
end

function M:planChapterRequests(chapter_title, chapter_text)
    local whole_prompt = self:buildSummaryPrompt(chapter_title, chapter_text)
    local estimated_tokens = estimateInputTokens(whole_prompt)
    if estimated_tokens <= SINGLE_REQUEST_ESTIMATE_LIMIT then
        return { chapter_text }, 1, estimated_tokens
    end

    local chunks = {}
    local start_pos = 1
    while start_pos <= #chapter_text do
        local end_pos = findSafeChunkEnd(chapter_text, start_pos, CHUNK_TARGET_BYTES)
        if end_pos < start_pos then
            return nil, nil, nil, _("Could not split this chapter safely. Nothing was sent.")
        end
        local chunk = chapter_text:sub(start_pos, end_pos)
        if trimText(chunk) ~= "" then table.insert(chunks, chunk) end
        start_pos = end_pos + 1
        while start_pos <= #chapter_text and chapter_text:sub(start_pos, start_pos):match("%s") do
            start_pos = start_pos + 1
        end
    end
    if #chunks < 2 then
        return nil, nil, nil, _("This chapter is larger than the single-request safety estimate, but could not be divided into usable sections. Nothing was sent.")
    end
    -- One request per section, plus one final consolidation request.
    return chunks, #chunks + 1, estimated_tokens
end

function M:generateChapterSummary(api_key, chapter_title, chunks)
    -- A normal chapter uses one Gemini generateContent request. A genuinely long chapter
    -- uses one request per section plus a final merge request, only after the
    -- user has explicitly accepted that total. No request is ever retried.
    if #chunks == 1 then
        return self:callGemini(api_key, self:buildSummaryPrompt(chapter_title, chunks[1]))
    end

    local section_summaries = {}
    for i, chunk in ipairs(chunks) do
        local prompt = self:buildChunkPrompt(chapter_title, chunk, i, #chunks)
        local summary, err, metadata = self:callGemini(api_key, prompt)
        if not summary then
            return nil, _("Stopped after section ") .. tostring(i) .. _(" of ") .. tostring(#chunks)
                .. _(". No retry was made. Earlier completed sections may already have used quota. Details: ")
                .. tostring(err)
        end
        if metadata and metadata.partial then
            metadata.scope = "section"
            metadata.section_index = i
            metadata.section_count = #chunks
            return summary, err, metadata
        end
        table.insert(section_summaries, summary)
    end

    local merge_prompt = self:buildMergePrompt(chapter_title, section_summaries)
    return self:callGemini(api_key, merge_prompt)
end

function M:runSummaryGeneration(api_key, chapter_title, book_title, chunks, request_count, cache_key, source_fingerprint)
    local NetworkMgr = require("ui/network/manager")
    local Trapper = require("ui/trapper")
    self.request_in_progress = true

    NetworkMgr:runWhenOnline(function()
        Trapper:wrap(function()
            local trap_ok, completed, result = pcall(function()
                return Trapper:dismissableRunInSubprocess(function()
                    local child_ok, summary, err, metadata = xpcall(function()
                        return self:generateChapterSummary(api_key, chapter_title, chunks)
                    end, debug.traceback)

                    if not child_ok then
                        logger.warn("ChapterSummariser: background task exception:", tostring(summary))
                        return { ok = false, error = tostring(summary) }
                    end
                    if type(summary) ~= "string" or summary == "" then
                        return { ok = false, error = tostring(err or "Gemini returned an empty recap.") }
                    end
                    return {
                        ok = true,
                        summary = summary,
                        partial = metadata and metadata.partial == true,
                        partial_scope = metadata and metadata.scope or "chapter",
                        section_index = metadata and metadata.section_index,
                        section_count = metadata and metadata.section_count,
                        warning = err,
                    }
                end, _("Generating recap…"))
            end)

            self.request_in_progress = false

            if not trap_ok then
                logger.warn("ChapterSummariser: subprocess helper exception:", tostring(completed))
                showMessage(_("KOReader could not start the Gemini task. No retry was made. Details: ") .. tostring(completed))
                return
            end
            if not completed then
                showMessage(_("The Gemini operation was interrupted. Google may already have received the request. Nothing was retried."))
                return
            end

            if type(result) == "table" and result.ok == true
                    and type(result.summary) == "string" and result.summary ~= "" then
                local display_text = result.summary
                if not result.partial and cache_key then
                    local saved, save_error = self:saveSummaryToCache(
                        cache_key, result.summary, chapter_title, book_title, source_fingerprint)
                    if not saved then
                        result.warning = (result.warning and (result.warning .. "\n\n") or "")
                            .. _("The recap was generated, but KOReader could not save it locally: ")
                            .. tostring(save_error or "unknown storage error")
                    end
                end
                if result.partial then
                    local partial_notice
                    if result.partial_scope == "section" then
                        partial_notice = _("PARTIAL SECTION NOTES: Only section ")
                            .. tostring(result.section_index or "?") .. _(" of ")
                            .. tostring(result.section_count or "?")
                            .. _(" was received. This is not a complete chapter recap. No retry was made.")
                    else
                        partial_notice = _("PARTIAL RECAP: Gemini returned an incomplete generation. This text may be incomplete. No retry was made.")
                    end
                    display_text = formatSummaryForReader(display_text) .. "\n\n" .. partial_notice
                    UIManager:show(TextViewer:new{ title = chapter_title .. " — " .. book_title .. _(" (partial)"), text = display_text })
                    if result.warning and result.warning ~= "" then
                        logger.warn("ChapterSummariser: partial recap:", tostring(result.warning))
                    end
                else
                    if result.warning and result.warning ~= "" then
                        display_text = display_text .. "\n\n" .. tostring(result.warning)
                    end
                    self:displaySummary(chapter_title, book_title, display_text, false)
                end
            else
                local err = type(result) == "table" and result.error or nil
                if type(err) ~= "string" or err == "" then
                    err = _("Gemini did not return a recap. No retry was made. Check KOReader's crash.log for details.")
                end
                logger.warn("ChapterSummariser: summary generation failed:", err)
                showMessage(err)
            end
        end)
    end)
end

function M:startFreshSummary(doc, entry, text, cache_key, source_fingerprint)
    local api_key = self:getAPIKey()
    if api_key == "" then
        showMessage(_("Add your API key in Chapter Summariser settings, then try again."))
        return
    end

    if self.request_in_progress then
        showMessage(_("A Gemini operation is already in progress. Please wait for it to finish."))
        return
    end

    local chunks, request_count, estimated_tokens, plan_error = self:planChapterRequests(entry.title, text)
    if not chunks then
        showMessage(tostring(plan_error or _("Could not prepare this chapter. Nothing was sent.")))
        return
    end

    local book_title = (self.ui and self.ui.doc_props and self.ui.doc_props.display_title) or doc.file or _("this book")

    -- Generate immediately. Long chapters are still chunked safely, but the user
    -- is not interrupted with a request-count confirmation.
    self:runSummaryGeneration(api_key, entry.title, book_title, chunks, request_count, cache_key, source_fingerprint)
end

function M:summariseSelectedChapter(doc, toc, entry, text, story_entries, story_index)
    local cache_key = self:getCacheKey(doc, entry)
    local source_fingerprint = fingerprintText(text)
    local book_title = (self.ui and self.ui.doc_props and self.ui.doc_props.display_title) or doc.file or _("this book")
    local cached = self:getCachedSummary(cache_key, source_fingerprint)

    local function generate_again()
        if story_index and story_entries and story_index > 0 then
            self:startMemoryAwareSummary(doc, toc, story_entries, story_index, entry, text, cache_key)
        else
            -- Front matter and non-story TOC entries remain summarizable, but
            -- are deliberately not added to the chronological story memory.
            self:startFreshSummary(doc, entry, text, cache_key, source_fingerprint)
        end
    end

    if cached then
        self:showCachedSummaryMenu(cached, entry.title, book_title, generate_again)
        return
    end

    -- Drop a stale entry when the EPUB content has changed.
    if self.summary_cache and self.summary_cache[cache_key] then
        self:removeCachedSummary(cache_key)
    end
    generate_again()
end

return M
