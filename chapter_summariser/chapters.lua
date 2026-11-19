-- Chapter Summariser: finding chapters and extracting their text.
-- SPOILER-CRITICAL: these functions decide where a chapter starts and ends and
-- where the reader currently is. Change with great care and test on a device.

local _ = require("gettext")
local common = require("chapter_summariser/common")
local showMessage = common.showMessage
local trimText = common.trimText
local hasExtension = common.hasExtension
local lowerTrim = common.lowerTrim

local M = {}

function M:getEPUBDocument()
    local doc = self.ui and self.ui.document
    if not doc then
        showMessage(_("No book is currently open."))
        return nil
    end
    if not hasExtension(doc.file, "epub") then
        showMessage(_("Chapter Summariser currently supports EPUB books only."))
        return nil
    end
    if type(doc.getToc) ~= "function"
            or type(doc.getTextFromXPointers) ~= "function"
            or type(doc.getXPointer) ~= "function"
            or type(doc.compareXPointers) ~= "function" then
        showMessage(_("This EPUB does not expose the chapter extraction interfaces required by the plugin."))
        return nil
    end
    return doc
end

function M:getTOC(doc)
    local ok, raw_toc = pcall(doc.getToc, doc)
    if not ok or type(raw_toc) ~= "table" or #raw_toc == 0 then
        showMessage(_("This EPUB has no usable table of contents. Try KOReader's alternative table of contents, then reopen the book."))
        return nil
    end

    local toc = {}
    for i, entry in ipairs(raw_toc) do
        if type(entry) == "table" then
            local title = entry.title or entry.name or ("TOC entry " .. tostring(i))
            local xpointer = entry.xpointer
            local page = tonumber(entry.page)
            local depth = tonumber(entry.depth) or 1
            local used_page_fallback = false

            if (type(xpointer) ~= "string" or xpointer == "") and page
                    and type(doc.getPageXPointer) == "function" then
                local ok_page, page_xpointer = pcall(doc.getPageXPointer, doc, page)
                if ok_page and type(page_xpointer) == "string" and page_xpointer ~= "" then
                    xpointer = page_xpointer
                    used_page_fallback = true
                end
            end

            if type(xpointer) == "string" and xpointer ~= "" then
                table.insert(toc, {
                    title = tostring(title),
                    xpointer = xpointer,
                    page = page,
                    depth = depth,
                    original_index = i,
                    page_fallback = used_page_fallback,
                })
            end
        end
    end

    if #toc == 0 then
        showMessage(_("KOReader returned TOC entries, but none had usable chapter positions."))
        return nil
    end
    return toc
end

local function isFrontMatterOrBackMatter(title)
    local t = lowerTrim(title)
    local excluded = {
        "^cover$", "^half title", "^title page$", "^copyright", "^contents$",
        "^table of contents$", "^dedication$", "^praise", "praise for", "^works by",
        "^also by", "newsletter", "^acknowledg", "^about the author", "^about the writer",
        "^author.?s note$", "^foreword$", "^preface$", "^epigraph$", "^index$",
        "^bibliography$", "^references$", "^notes$", "^endnotes$", "^glossary$",
        "^permissions$", "^advertisement", "^other books", "^books by",
    }
    for unused, pattern in ipairs(excluded) do
        if t:match(pattern) or t:find(pattern:gsub("^%^", ""), 1, true) then
            return true
        end
    end
    return false
end

local function isPartOrStructuralHeading(title)
    local t = lowerTrim(title)
    return t:match("^part%s+") ~= nil
        or t:match("^book%s+") ~= nil
        or t:match("^volume%s+") ~= nil
        or t:match("^section%s+") ~= nil
end

local function isExplicitStoryChapter(title)
    local t = lowerTrim(title)
    return t:match("^chapter%s+") ~= nil
        or t:match("^prologue") ~= nil
        or t:match("^epilogue") ~= nil
        or t:match("^interlude") ~= nil
end

function M:getStoryEntries(toc)
    -- Prefer explicit numbered chapter labels. If the TOC has named chapters,
    -- infer their level from the hierarchy, while retaining prologues,
    -- epilogues and interludes as story entries in their correct TOC order.
    local explicit = {}
    local numbered_chapter_count = 0
    for toc_index, entry in ipairs(toc or {}) do
        if isExplicitStoryChapter(entry.title) then
            table.insert(explicit, {
                title = entry.title,
                xpointer = entry.xpointer,
                depth = entry.depth,
                toc_index = toc_index,
                original_index = entry.original_index,
                page = entry.page,
                page_fallback = entry.page_fallback,
            })
            if lowerTrim(entry.title):match("^chapter%s+") then
                numbered_chapter_count = numbered_chapter_count + 1
            end
        end
    end
    if numbered_chapter_count > 0 then
        return explicit
    end

    -- Named chapters are often nested beneath Part headings. Do not let a
    -- top-level Prologue alone become the inferred chapter depth; keep it as
    -- an explicit story entry and infer the named chapter level separately.
    local base_depth = nil
    for unused, entry in ipairs(toc or {}) do
        if not isFrontMatterOrBackMatter(entry.title)
                and not isPartOrStructuralHeading(entry.title)
                and not isExplicitStoryChapter(entry.title) then
            local depth = tonumber(entry.depth) or 1
            if not base_depth or depth < base_depth then base_depth = depth end
        end
    end

    local inferred = {}
    for toc_index, entry in ipairs(toc or {}) do
        local depth = tonumber(entry.depth) or 1
        local explicit_story = isExplicitStoryChapter(entry.title)
        local is_named_chapter = base_depth ~= nil and depth == base_depth
            and not explicit_story
            and not isFrontMatterOrBackMatter(entry.title)
            and not isPartOrStructuralHeading(entry.title)
        if explicit_story or is_named_chapter then
            table.insert(inferred, {
                title = entry.title,
                xpointer = entry.xpointer,
                depth = entry.depth,
                toc_index = toc_index,
                original_index = entry.original_index,
                page = entry.page,
                page_fallback = entry.page_fallback,
            })
        end
    end
    return inferred
end

local function getDocumentEndXPointer(doc)
    -- Ask the EPUB engine for the true document end. Each probe is guarded,
    -- and the current reading position is restored before returning.
    local ok_count, page_count = pcall(doc.getPageCount, doc)
    if not ok_count or not tonumber(page_count) or page_count < 1 then
        return nil
    end

    local ok_start, saved_xp = pcall(doc.getXPointer, doc)
    if not ok_start then saved_xp = nil end

    local after_last_page, after_goto = nil, nil
    pcall(function()
        local candidate = doc:getPageXPointer(page_count + 1)
        if candidate and candidate ~= saved_xp then
            after_last_page = candidate
        end
    end)
    pcall(function()
        doc:gotoPos(2 ^ 30)
        local candidate = doc:getXPointer()
        if candidate and candidate ~= saved_xp then
            after_goto = candidate
        end
    end)

    if saved_xp then
        pcall(doc.gotoXPointer, doc, saved_xp)
    end

    local function is_valid(candidate)
        if not candidate or candidate == saved_xp then return false end
        local ok, valid = pcall(function()
            return doc:isXPointerInDocument(candidate)
                and (not saved_xp or doc:compareXPointers(saved_xp, candidate) == 1)
        end)
        return ok and valid == true
    end

    if is_valid(after_last_page) then
        return after_last_page
    end
    if is_valid(after_goto) then
        local ok_page, page = pcall(doc.getPageFromXPointer, doc, after_goto)
        if not ok_page or not page or page == page_count then
            return after_goto
        end
    end

    -- Last-resort fallback mirrors KOAssistant's extraction helper: use the
    -- start of the last page rather than inventing an end boundary. This may
    -- omit the last page's text, but cannot include text from another chapter.
    local ok_last, last_page_xp = pcall(doc.getPageXPointer, doc, page_count)
    if ok_last then return last_page_xp end
    return nil
end

function M:findEndBoundary(doc, toc, start_index)
    local start_entry = toc[start_index]
    for i = start_index + 1, #toc do
        local next_entry = toc[i]
        if next_entry.depth <= start_entry.depth then
            return next_entry.xpointer, next_entry.title, next_entry.page_fallback
        end
    end
    return getDocumentEndXPointer(doc), nil, false
end

function M:findStoryEndBoundary(doc, story_entries, story_index)
    -- Story entries can sit at different TOC depths (for example, a top-level
    -- Prologue followed by named chapters nested under Part 1). The next story
    -- entry, not the next TOC item at the same depth, is the reliable boundary.
    local next_entry = story_entries and story_entries[story_index + 1]
    if next_entry and next_entry.xpointer then
        return next_entry.xpointer, next_entry.title, next_entry.page_fallback
    end
    return getDocumentEndXPointer(doc), nil, false
end

function M:extractChapterText(doc, start_entry, end_xpointer)
    if not end_xpointer then
        return nil, _("I couldn't determine this chapter's end safely. Nothing was sent.")
    end

    if type(doc.isXPointerInDocument) == "function" then
        local ok_start, start_valid = pcall(doc.isXPointerInDocument, doc, start_entry.xpointer)
        local ok_end, end_valid = pcall(doc.isXPointerInDocument, doc, end_xpointer)
        if (ok_start and not start_valid) or (ok_end and not end_valid) then
            return nil, _("KOReader marked a chapter boundary as outside the EPUB document. Nothing was sent.")
        end
    end

    local ok_order, order = pcall(doc.compareXPointers, doc, start_entry.xpointer, end_xpointer)
    if not ok_order or order ~= 1 then
        return nil, _("The selected chapter boundaries are invalid or out of order. Nothing was sent.")
    end

    -- getTextFromXPointers can move the reader's internal position. Preserve it.
    local saved_xp
    local saved_ok, saved_value = pcall(doc.getXPointer, doc)
    if saved_ok then saved_xp = saved_value end

    local ok_text, extracted = pcall(doc.getTextFromXPointers, doc,
        start_entry.xpointer, end_xpointer, false)

    if saved_xp then
        pcall(doc.gotoXPointer, doc, saved_xp)
    end

    if not ok_text or type(extracted) ~= "string" then
        return nil, _("KOReader could not extract the selected chapter text. Nothing was sent.")
    end

    extracted = trimText(extracted)
    if extracted == "" then
        return nil, _("KOReader returned no readable text for this chapter. Nothing was sent.")
    end
    return extracted
end

-- The saved reading position is the TOP of the displayed page, and in many
-- EPUBs that sits just before the chapter's table-of-contents anchor (the
-- anchor is on the chapter heading, not the start of its file). On the first
-- page of a chapter the position therefore compared as "before" the chapter,
-- so the plugin thought the reader was still in the previous chapter.
-- KOReader's own status bar counts a chapter as current from the page it
-- starts on; this does the same. It is spoiler-safe: everything up to the end
-- of the current page is already on screen, and text extraction stays bounded
-- by the end of the current page and the chapter's end.
local function advanceToChapterOnPage(doc, story_entries, index, current_page)
    if not current_page or type(doc.getPageFromXPointer) ~= "function" then return index end
    local next_index = (index or 0) + 1
    while story_entries[next_index] do
        local ok, page = pcall(doc.getPageFromXPointer, doc, story_entries[next_index].xpointer)
        page = ok and tonumber(page) or nil
        if not page or page > current_page then break end
        index = next_index
        next_index = next_index + 1
    end
    return index
end

function M:getCurrentStoryIndex(doc, story_entries)
    local ok, current_xpointer = pcall(doc.getXPointer, doc)
    if not ok or type(current_xpointer) ~= "string" then return nil end
    local current_index = nil
    for i, entry in ipairs(story_entries or {}) do
        local compared, order = pcall(doc.compareXPointers, doc, entry.xpointer, current_xpointer)
        if not compared then return nil end
        if order == 0 or order == 1 then
            current_index = i
        elseif order == -1 then
            break
        end
    end
    local current_page
    if type(doc.getPageFromXPointer) == "function" then
        local ok_page, page = pcall(doc.getPageFromXPointer, doc, current_xpointer)
        current_page = ok_page and tonumber(page) or nil
    end
    return advanceToChapterOnPage(doc, story_entries, current_index, current_page)
end

-- Return the story chapter currently represented on screen and a safe XPointer
-- immediately after the current page. Using the next page's start includes the
-- page the reader is looking at; clamping to the chapter end prevents the range
-- from ever entering a later chapter that starts on the same page.
function M:getThisChapterSoFarPosition(doc, story_entries)
    if type(doc.getPageFromXPointer) ~= "function" or type(doc.getPageXPointer) ~= "function" then
        return nil, nil, nil, nil, _("This KOReader EPUB reader does not expose the page-position functions needed for a spoiler-safe reading-position recap. Nothing was sent.")
    end

    local ok_current, current_xpointer = pcall(doc.getXPointer, doc)
    if not ok_current or type(current_xpointer) ~= "string" or current_xpointer == "" then
        return nil, nil, nil, nil, _("I couldn't read your current EPUB position. Nothing was sent.")
    end

    local ok_page, current_page = pcall(doc.getPageFromXPointer, doc, current_xpointer)
    current_page = ok_page and tonumber(current_page) or nil
    if not current_page or current_page < 1 then
        return nil, nil, nil, nil, _("I couldn't determine the current page safely. Nothing was sent.")
    end

    local page_end_xpointer
    local ok_next, next_page_xpointer = pcall(doc.getPageXPointer, doc, current_page + 1)
    if ok_next and type(next_page_xpointer) == "string" and next_page_xpointer ~= "" then
        page_end_xpointer = next_page_xpointer
        if type(doc.isXPointerInDocument) == "function" then
            local valid_ok, valid = pcall(doc.isXPointerInDocument, doc, page_end_xpointer)
            if valid_ok and not valid then page_end_xpointer = nil end
        end
    end

    -- At the end of the EPUB there may be no next-page bookmark. Use the
    -- document-end helper, which restores the reader's position after probing.
    if not page_end_xpointer then
        local ok_count, page_count = pcall(doc.getPageCount, doc)
        page_count = ok_count and tonumber(page_count) or nil
        if page_count and current_page >= page_count then
            page_end_xpointer = getDocumentEndXPointer(doc)
        end
    end
    if type(page_end_xpointer) ~= "string" or page_end_xpointer == "" then
        return nil, nil, nil, nil, _("I couldn't determine the end of the current page safely. Nothing was sent.")
    end
    local current_to_page_end_ok, current_to_page_end = pcall(
        doc.compareXPointers, doc, current_xpointer, page_end_xpointer)
    if not current_to_page_end_ok or current_to_page_end ~= 1 then
        return nil, nil, nil, nil, _("The current page boundary could not be validated. To avoid spoilers, nothing was sent.")
    end

    -- Determine the chapter from the reading position, counting a chapter that
    -- starts on the current page as current (see advanceToChapterOnPage).
    local current_index = nil
    for i, entry in ipairs(story_entries or {}) do
        local compared, order = pcall(doc.compareXPointers, doc, entry.xpointer, current_xpointer)
        if not compared then
            return nil, nil, nil, nil, _("KOReader could not compare your reading position with chapter boundaries. Nothing was sent.")
        end
        if order == 0 or order == 1 then
            current_index = i
        elseif order == -1 then
            break
        end
    end
    current_index = advanceToChapterOnPage(doc, story_entries, current_index, current_page)
    if not current_index then
        return nil, nil, nil, nil, _("Your current page appears to be before the first story chapter. Nothing was sent.")
    end

    local story_entry = story_entries[current_index]
    local chapter_end_xpointer = self:findStoryEndBoundary(doc, story_entries, current_index)
    if type(chapter_end_xpointer) ~= "string" or chapter_end_xpointer == "" then
        return nil, nil, nil, nil, _("I couldn't determine where this chapter ends. To avoid spoilers, nothing was sent.")
    end

    local end_compare_ok, end_vs_page = pcall(doc.compareXPointers, doc, chapter_end_xpointer, page_end_xpointer)
    if not end_compare_ok then
        return nil, nil, nil, nil, _("KOReader could not validate the chapter boundary. Nothing was sent.")
    end
    local cutoff_xpointer = page_end_xpointer
    if end_vs_page == 1 or end_vs_page == 0 then
        cutoff_xpointer = chapter_end_xpointer
    end

    local start_compare_ok, start_vs_cutoff = pcall(doc.compareXPointers, doc, story_entry.xpointer, cutoff_xpointer)
    if not start_compare_ok or start_vs_cutoff ~= 1 then
        return nil, nil, nil, nil, _("There isn't enough readable text in the current chapter yet. Turn further into the chapter and try again. Nothing was sent.")
    end

    local chapter_page, chapter_last_page
    local ok_start_page, start_page = pcall(doc.getPageFromXPointer, doc, story_entry.xpointer)
    if ok_start_page then chapter_page = tonumber(start_page) end
    local ok_end_page, end_page = pcall(doc.getPageFromXPointer, doc, chapter_end_xpointer)
    if ok_end_page then chapter_last_page = tonumber(end_page) end
    local page_in_chapter, pages_in_chapter
    if chapter_page and chapter_page >= 1 then
        page_in_chapter = math.max(1, current_page - chapter_page + 1)
    end
    if chapter_page and chapter_last_page and chapter_last_page >= chapter_page then
        pages_in_chapter = math.max(1, chapter_last_page - chapter_page)
        if chapter_last_page > chapter_page then
            -- If the chapter boundary occurs partway down its final page, that
            -- page contains some of this chapter and belongs in the count.
            local ok_end_page_start, end_page_start = pcall(doc.getPageXPointer, doc, chapter_last_page)
            if ok_end_page_start and type(end_page_start) == "string" and end_page_start ~= "" then
                local ok_boundary_position, boundary_position = pcall(
                    doc.compareXPointers, doc, chapter_end_xpointer, end_page_start)
                if ok_boundary_position and boundary_position == 1 then
                    pages_in_chapter = pages_in_chapter + 1
                end
            end
        end
        if page_in_chapter then pages_in_chapter = math.max(pages_in_chapter, page_in_chapter) end
    end

    return current_index, cutoff_xpointer, page_in_chapter, pages_in_chapter, nil
end

return M
