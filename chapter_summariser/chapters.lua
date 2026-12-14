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

-- ===== Which table-of-contents entries are story chapters =====
--
-- EPUB tables of contents vary a lot. The rules below were checked against a
-- library of 150+ real EPUBs (see tests/ in the repository). In order:
--   1. Entries labelled as chapters ("Chapter 3", "Kapitel 3", ...) win.
--   2. Otherwise pick the table-of-contents level that holds the chapters,
--      skipping front/back matter and Part headings.
--   3. If the book lists only Parts, use the Parts.
--   4. If nothing else works, use the deepest entries, so a book is never
--      left with no chapters at all.

local function isFrontMatterOrBackMatter(title)
    local t = lowerTrim(title)
    -- Publisher pages written in square brackets, e.g. "[Buch]", "[Autor]".
    if t:match("^%[.*%]$") then return true end
    local excluded = {
        "^cover$", "^half title", "^title page$", "^copyright", "^contents$",
        "^table of contents$", "^dedication$", "^praise", "praise for", "^works by",
        "^also by", "newsletter", "^acknowledg", "^about the author", "^about the writer",
        "^author.?s note$", "^preface$", "^epigraph$", "^index$",
        "^bibliography$", "^references$", "^notes$", "^endnotes$", "^glossary$",
        "^permissions$", "^advertisement", "^other books", "^books by",
        "excerpt", "^illustrations$", "^biographical note", "^reading group",
        "^inhalt", "^impressum", "^widmung", "^danksagung",
        "^titlepage$", "^introduction$", "^foreword",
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
        -- "The Beaucarne Manuscript: Part 1"
        or t:match(":%s*part%s+%w+$") ~= nil
        -- German: "Erster Teil - Das Glücksrad", "Teil 2"
        or t:match("^teil%s+") ~= nil
        or t:match("^[%a\128-\255]+%s+teil%f[%A]") ~= nil
end

-- A numbered chapter label: "Chapter 3", "Kapitel 3", "Erstes Kapitel".
local function isNumberedChapterLabel(title)
    local t = lowerTrim(title)
    return t:match("^chapter%s+") ~= nil
        or t:match("^kapitel%s+") ~= nil
        or t:match("^[%a\128-\255]+s%s+kapitel%f[%A]") ~= nil
end

local function isExplicitStoryChapter(title)
    local t = lowerTrim(title)
    return isNumberedChapterLabel(title)
        or t:match("^prolog") ~= nil
        or t:match("^epilog") ~= nil
        or t:match("^interlude") ~= nil
end

-- A plain number as a title: "7", "VII", "7.", "7. April 1912".
local function looksNumbered(title)
    local t = lowerTrim(title)
    return t:match("^%d+[%.:]?$") ~= nil
        or t:match("^%d+[%.:]%s") ~= nil
        or t:match("^[ivxlc]+[%.:]?$") ~= nil
end

local function storyEntry(toc_index, entry)
    return {
        title = entry.title,
        xpointer = entry.xpointer,
        depth = entry.depth,
        toc_index = toc_index,
        original_index = entry.original_index,
        page = entry.page,
        page_fallback = entry.page_fallback,
    }
end

-- Pages after the story: author notes, adverts, a preview of another book.
-- Only clear cases, so a closing section such as "Coda" is never cut off.
local function isBackPages(title)
    local t = lowerTrim(title)
    local patterns = {
        "^about ", "^copyright", "acknowledg", "afterword", "^author.?s note", "^author’s note",
        "^author.?s statement", "^author’s statement", "^by %a", "^also by", "^books by",
        "^other books", "^appendix", "^glossary", "^notes$", "^final notes$", "^endnotes",
        "^bibliography", "^references$", "^index$", "^permissions", "^praise", "excerpt",
        "teaser", "don.?t miss", "don’t miss", "newsletter", "^advertisement", "^danksagung",
        "^impressum",
    }
    for unused, pattern in ipairs(patterns) do
        if t:match(pattern) then return true end
    end
    return false
end

local function findStoryEntries(toc)

    -- 1. Explicit numbered chapter labels, plus prologues, epilogues and
    -- interludes, in their table-of-contents order.
    local explicit = {}
    local numbered_chapter_count = 0
    for toc_index, entry in ipairs(toc) do
        if isExplicitStoryChapter(entry.title) then
            explicit[#explicit + 1] = storyEntry(toc_index, entry)
            if isNumberedChapterLabel(entry.title) then
                numbered_chapter_count = numbered_chapter_count + 1
            end
        end
    end
    if numbered_chapter_count > 0 then
        return explicit
    end

    -- 2. Find the level that holds named or numbered chapters. Count the
    -- possible chapter entries (and how many look like plain numbers) at
    -- each level. A top-level Prologue is kept as an explicit story entry
    -- and does not decide the chapter level on its own.
    local count, numbered = {}, {}
    local base_depth, part_depth, max_depth = nil, nil, 0
    for unused, entry in ipairs(toc) do
        local depth = tonumber(entry.depth) or 1
        if depth > max_depth then max_depth = depth end
        if isPartOrStructuralHeading(entry.title) then
            if not part_depth or depth < part_depth then part_depth = depth end
        elseif not isFrontMatterOrBackMatter(entry.title)
                and not isExplicitStoryChapter(entry.title) then
            count[depth] = (count[depth] or 0) + 1
            if looksNumbered(entry.title) then numbered[depth] = (numbered[depth] or 0) + 1 end
            if not base_depth or depth < base_depth then base_depth = depth end
        end
    end

    local function nextLevelBelow(depth)
        for d = depth + 1, max_depth do
            if (count[d] or 0) > 0 then return d end
        end
    end

    local top_depth = base_depth
    if base_depth then
        -- a) One lone entry at the top (a book-title wrapper, or a stray page
        --    such as "By Larry McMurtry") never hides the real chapters.
        local deeper = nextLevelBelow(base_depth)
        if deeper and (count[base_depth] or 0) <= 1 and (count[deeper] or 0) >= 3 then
            base_depth = deeper
        end
        -- b) Numbered chapters grouped under named Parts ("Det.-Ret." with
        --    chapters 1, 2, 3 ... beneath it): when the next level down is
        --    mostly plain numbers and has at least twice as many entries,
        --    those numbers are the chapters.
        deeper = nextLevelBelow(base_depth)
        if deeper and (count[deeper] or 0) >= 4
                and (count[deeper] or 0) >= 2 * (count[base_depth] or 0)
                and (numbered[deeper] or 0) >= 0.6 * count[deeper] then
            base_depth = deeper
        end
        -- c) Part headings with more entries directly beneath them than at
        --    the chosen level: the level beneath the Parts is the chapters.
        if part_depth and part_depth + 1 ~= base_depth
                and (count[part_depth + 1] or 0) > (count[base_depth] or 0) then
            base_depth = part_depth + 1
        end
    end

    local inferred = {}
    if base_depth then
        for toc_index, entry in ipairs(toc) do
            local depth = tonumber(entry.depth) or 1
            local explicit_story = isExplicitStoryChapter(entry.title)
            -- When the chapters are below the top level, a higher section with
            -- nothing beneath it (an opening section such as "Gray Mercedes")
            -- is a chapter in its own right.
            local following = toc[toc_index + 1]
            local is_leaf = not following or (tonumber(following.depth) or 1) <= depth
            local standalone_section = depth < base_depth and depth >= top_depth and is_leaf
            local is_named_chapter = (depth == base_depth or standalone_section)
                and not explicit_story
                and not isFrontMatterOrBackMatter(entry.title)
                and not isPartOrStructuralHeading(entry.title)
            if explicit_story or is_named_chapter then
                local item = storyEntry(toc_index, entry)
                item.standalone = standalone_section and not explicit_story
                inferred[#inferred + 1] = item
            end
        end
        -- Standalone sections after the last real chapter are back matter
        -- ("About Stephen King", "Author's Afterword"): leave them out.
        while #inferred > 0 and inferred[#inferred].standalone do
            table.remove(inferred)
        end
        for unused, item in ipairs(inferred) do item.standalone = nil end
    end
    if #inferred > 0 then return inferred end

    -- 3. The table of contents lists only Parts (and front/back matter):
    -- treat each Part as a chapter.
    for toc_index, entry in ipairs(toc) do
        if isPartOrStructuralHeading(entry.title) or isExplicitStoryChapter(entry.title) then
            inferred[#inferred + 1] = storyEntry(toc_index, entry)
        end
    end
    if #inferred > 0 then return inferred end

    -- 4. Last resort: every entry that has no entries beneath it.
    for toc_index, entry in ipairs(toc) do
        local following = toc[toc_index + 1]
        local is_leaf = not following or (tonumber(following.depth) or 1) <= (tonumber(entry.depth) or 1)
        if is_leaf and not isFrontMatterOrBackMatter(entry.title) then
            inferred[#inferred + 1] = storyEntry(toc_index, entry)
        end
    end
    return inferred
end

function M:getStoryEntries(toc)
    toc = toc or {}
    local story_entries = findStoryEntries(toc)
    -- Note where the back pages begin, so the last chapter ends there.
    local last = story_entries[#story_entries]
    if last then
        for i = last.toc_index + 1, #toc do
            local entry = toc[i]
            if (tonumber(entry.depth) or 1) <= (tonumber(last.depth) or 1) and isBackPages(entry.title) then
                last.back_pages_xpointer = entry.xpointer
                last.back_pages_title = entry.title
                last.back_pages_fallback = entry.page_fallback
                break
            end
        end
    end
    return story_entries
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
    local last = story_entries and story_entries[story_index]
    if last and last.back_pages_xpointer then
        return last.back_pages_xpointer, last.back_pages_title, last.back_pages_fallback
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

-- Says where the plugin thinks the story starts, so a wrongly detected book
-- is obvious to the reader and easy to report.
function M:describeFirstStoryChapter(story_entries)
    local first = story_entries and story_entries[1]
    if not first then
        return _("No story chapters were found in this book's table of contents. If this is wrong, please report the book.")
    end
    return _("Chapter Summariser found ") .. tostring(#story_entries) .. _(" chapters; the first is “")
        .. tostring(first.title) .. _("”. If that looks wrong for this book, please report it.")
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
    return current_index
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

    -- Determine the chapter from the actual reading bookmark, not from text
    -- that may appear later on the same displayed page. This is the safer choice
    -- when a new chapter heading is visible below the reader's saved position.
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
    if not current_index then
        return nil, nil, nil, nil, _("Your current page appears to be before the first story chapter. Nothing was sent.")
            .. "\n\n" .. self:describeFirstStoryChapter(story_entries)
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
        -- Reading the back pages counts as the chapter's last page.
        if page_in_chapter and cutoff_xpointer == chapter_end_xpointer and current_page >= chapter_last_page then
            page_in_chapter = math.min(page_in_chapter, pages_in_chapter)
        end
        if page_in_chapter then pages_in_chapter = math.max(pages_in_chapter, page_in_chapter) end
    end

    return current_index, cutoff_xpointer, page_in_chapter, pages_in_chapter, nil
end

return M
