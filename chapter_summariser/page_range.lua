-- Chapter Summariser: Summarise Page Range.
-- A temporary, detailed recap of the pages the reader chooses. The end page
-- can never be after the page the reader is on, so nothing unread is sent.
-- Like This Chapter So Far, it reads existing Book Memory for background but
-- never fills it in, and nothing is saved.

local MultiInputDialog = require("ui/widget/multiinputdialog")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local common = require("chapter_summariser/common")
local showMessage = common.showMessage
local trimText = common.trimText
local formatSummaryForReader = common.formatSummaryForReader
local estimateInputTokens = common.estimateInputTokens
local splitIntoSections = common.splitIntoSections
local SINGLE_REQUEST_ESTIMATE_LIMIT = common.SINGLE_REQUEST_ESTIMATE_LIMIT
local CHUNK_TARGET_BYTES = common.CHUNK_TARGET_BYTES
local MEMORY_VERSION = common.MEMORY_VERSION

local M = {}

-- Index of the story chapter that contains xpointer, or nil when it is before
-- the first story chapter.
function M:getStoryIndexAtXPointer(doc, story_entries, xpointer)
    local found
    for i, entry in ipairs(story_entries or {}) do
        local ok, order = pcall(doc.compareXPointers, doc, entry.xpointer, xpointer)
        if not ok then return nil end
        if order == 0 or order == 1 then
            found = i
        elseif order == -1 then
            break
        end
    end
    return found
end

-- Checks the two typed page numbers. Returns the numbers, or nil and a
-- message for the reader.
function M:validatePageRange(from_text, to_text, current_page)
    local from_page = tonumber(trimText(from_text or ""))
    local to_page = tonumber(trimText(to_text or ""))
    if not from_page or not to_page or from_page ~= math.floor(from_page) or to_page ~= math.floor(to_page) then
        return nil, nil, _("Please enter whole page numbers in both boxes.")
    end
    if from_page < 1 then
        return nil, nil, _("The first page of the book is page 1.")
    end
    if to_page > current_page then
        return nil, nil, _("The end page can't be after the page you're on (page ")
            .. tostring(current_page) .. _("). This avoids spoilers.")
    end
    if from_page > to_page then
        return nil, nil, _("The start page must be the same as or before the end page.")
    end
    return from_page, to_page
end

function M:generatePageRangeSummary(api_key, prior_context, range_text)
    local whole_prompt = self:buildPageRangePrompt(prior_context, range_text)
    if estimateInputTokens(whole_prompt) <= SINGLE_REQUEST_ESTIMATE_LIMIT then
        local response, err, metadata = self:callGemini(api_key, whole_prompt)
        if not response then return nil, tostring(err or "Gemini did not return a response.") end
        if metadata and metadata.partial then
            return nil, tostring(err or _("Gemini returned an incomplete response. No retry was made."))
        end
        return trimText(response)
    end

    -- A very long range: one request per section, then one to combine them.
    local chunks = splitIntoSections(range_text, CHUNK_TARGET_BYTES, true)
    if not chunks or #chunks < 2 then
        return nil, _("These pages are too long for one request and could not be divided safely. Try a shorter range. Nothing was sent.")
    end
    local section_notes = {}
    for i, chunk in ipairs(chunks) do
        local response, err, metadata = self:callGemini(api_key,
            self:buildPageRangeSectionPrompt(prior_context, chunk, i, #chunks))
        if not response then
            return nil, _("Stopped after section ") .. tostring(i - 1) .. _(" of ") .. tostring(#chunks)
                .. _(". Earlier requests may already have used quota. Details: ") .. tostring(err)
        end
        if metadata and metadata.partial then
            return nil, _("Gemini returned an incomplete section. Earlier requests may already have used quota.")
        end
        section_notes[#section_notes + 1] = trimText(response)
    end
    local merged, err, metadata = self:callGemini(api_key, self:buildPageRangeMergePrompt(prior_context, section_notes))
    if not merged then
        return nil, _("The pages were noted, but the final recap could not be completed. Details: ") .. tostring(err)
    end
    if metadata and metadata.partial then
        return nil, _("Gemini returned an incomplete final recap.")
    end
    return trimText(merged)
end

function M:runPageRangeSummary(api_key, heading, prior_context, range_text)
    self:runGeminiTask{
        progress_text = _("Summarising pages…"),
        log_label = "Page Range subprocess",
        start_failed = _("KOReader could not start Summarise Page Range. Details: "),
        interrupted = _("Summarise Page Range was interrupted. Google may already have received a request."),
        work = function()
            local summary, err = self:generatePageRangeSummary(api_key, prior_context, range_text)
            if type(summary) ~= "string" or summary == "" then
                return { ok = false, error = tostring(err or "Gemini returned an empty summary.") }
            end
            return { ok = true, summary = summary }
        end,
        on_done = function(result)
            if type(result) ~= "table" or result.ok ~= true
                    or type(result.summary) ~= "string" or result.summary == "" then
                local detail = type(result) == "table" and result.error or nil
                showMessage(tostring(detail or _("Gemini did not return a summary for those pages.")))
                return
            end
            -- Temporary: nothing is cached and Book Memory is not changed.
            UIManager:show(TextViewer:new{
                title = _("Page Range Summary"),
                text = heading .. "\n\n" .. formatSummaryForReader(result.summary),
            })
        end,
    }
end

-- Gathers the chosen pages and starts the request.
function M:summarisePageRange(doc, toc, story_entries, from_page, to_page, current_page, current_page_end)
    local ok_start, start_xpointer = pcall(doc.getPageXPointer, doc, from_page)
    if not ok_start or type(start_xpointer) ~= "string" or start_xpointer == "" then
        showMessage(_("I couldn't find the start of page ") .. tostring(from_page) .. _(". Nothing was sent."))
        return
    end

    -- The end is the start of the page after to_page. For the current page,
    -- use the same validated boundary as This Chapter So Far.
    local end_xpointer
    if to_page >= current_page then
        end_xpointer = current_page_end
    else
        local ok_end, next_start = pcall(doc.getPageXPointer, doc, to_page + 1)
        if ok_end and type(next_start) == "string" and next_start ~= "" then
            end_xpointer = next_start
        end
    end
    -- Belt and braces: the end must never be after the current page's end.
    local ok_cmp, order = pcall(doc.compareXPointers, doc, end_xpointer, current_page_end)
    if not end_xpointer or not ok_cmp or (order ~= 0 and order ~= 1) then
        showMessage(_("The end of those pages could not be checked safely. To avoid spoilers, nothing was sent."))
        return
    end

    local range_text, extraction_error = self:extractChapterText(doc, { xpointer = start_xpointer }, end_xpointer)
    if not range_text then
        showMessage(tostring(extraction_error or _("I couldn't extract those pages. Nothing was sent.")))
        return
    end
    if trimText(range_text) == "" then
        showMessage(_("There is no text on those pages. Nothing was sent."))
        return
    end

    local api_key = self:requireAPIKey()
    if not api_key then return end
    if self:isGeminiBusy() then return end

    -- Background: existing notes from chapters before the one the range starts
    -- in. Read only; never filled in or changed here.
    local start_index = self:getStoryIndexAtXPointer(doc, story_entries, start_xpointer)
    local end_index = self:getStoryIndexAtXPointer(doc, story_entries, end_xpointer)
    local prior_context = ""
    if start_index then
        local book_key, signature = self:getBookMemoryIdentity(doc, toc)
        local record = self.book_memories and self.book_memories[book_key]
        if type(record) == "table" and record.signature == signature and record.version == MEMORY_VERSION then
            prior_context = self:buildPriorBriefContext(record, story_entries, start_index)
        end
    end

    local pages_label = from_page == to_page
        and (_("Page ") .. tostring(from_page))
        or (_("Pages ") .. tostring(from_page) .. "–" .. tostring(to_page))
    local heading = pages_label
    if start_index then
        local chapters = story_entries[start_index].title
        if end_index and end_index ~= start_index then
            chapters = chapters .. _(" to ") .. story_entries[end_index].title
        end
        heading = chapters .. "\n" .. pages_label
    end

    self:runPageRangeSummary(api_key, heading, prior_context, range_text)
end

function M:onChapterSummariserPageRange()
    local doc = self:getEPUBDocument()
    if not doc then return end
    local toc = self:getTOC(doc)
    if not toc then return end
    local story_entries = self:getStoryEntries(toc)
    if #story_entries == 0 then
        showMessage(_("I couldn't identify story chapters in this EPUB's table of contents."))
        return
    end
    if self:isGeminiBusy() then return end

    -- Current page and the validated end of it (shared with This Chapter So Far).
    local current_index, current_page_end, _page_in_chapter, _pages_in_chapter, position_error =
        self:getThisChapterSoFarPosition(doc, story_entries)
    if not current_index then
        showMessage(tostring(position_error or _("I couldn't determine your current page safely. Nothing was sent.")))
        return
    end
    local ok_xp, current_xpointer = pcall(doc.getXPointer, doc)
    local ok_page, current_page = pcall(doc.getPageFromXPointer, doc, ok_xp and current_xpointer or nil)
    current_page = ok_page and tonumber(current_page) or nil
    if not current_page then
        showMessage(_("I couldn't determine your current page safely. Nothing was sent."))
        return
    end

    local default_from = current_page
    local ok_cp, chapter_page = pcall(doc.getPageFromXPointer, doc, story_entries[current_index].xpointer)
    if ok_cp and tonumber(chapter_page) then default_from = tonumber(chapter_page) end

    local dialog
    dialog = MultiInputDialog:new{
        title = _("Summarise Page Range"),
        fields = {
            {
                description = _("From page"),
                text = tostring(default_from),
                input_type = "number",
            },
            {
                description = _("To page (up to ") .. tostring(current_page) .. ")",
                text = tostring(current_page),
                input_type = "number",
            },
        },
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function() UIManager:close(dialog) end,
                },
                {
                    text = _("Summarise"),
                    is_enter_default = true,
                    callback = function()
                        local fields = dialog:getFields()
                        local from_page, to_page, problem =
                            self:validatePageRange(fields[1], fields[2], current_page)
                        if not from_page then
                            showMessage(problem)
                            return
                        end
                        UIManager:close(dialog)
                        self:summarisePageRange(doc, toc, story_entries, from_page, to_page,
                            current_page, current_page_end)
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    if dialog.onShowKeyboard then dialog:onShowKeyboard() end
end

return M
