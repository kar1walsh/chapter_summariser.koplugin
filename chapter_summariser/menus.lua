-- Chapter Summariser: menus, screens and gesture actions.
-- Menu names, order and gesture handlers are unchanged from v2.0.0.

local ConfirmBox = require("ui/widget/confirmbox")
local Device = require("device")
local InputDialog = require("ui/widget/inputdialog")
local Menu = require("ui/widget/menu")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local common = require("chapter_summariser/common")
local showMessage = common.showMessage
local trimText = common.trimText
local fingerprintText = common.fingerprintText
local formatSummaryForReader = common.formatSummaryForReader

local M = {}

-- KOReader closes a Menu after any tap on it. These ones stay open underneath
-- what they open, so Back returns to them. Their Back item and the X close them.
local function stackedMenu(options)
    options.is_enable_shortcut = false
    local menu = Menu:new(options)
    menu.onMenuSelect = function(_, item)
        if item.callback then item.callback() end
        return true
    end
    return menu
end

function M:addToMainMenu(menu_items)
    menu_items.chapter_summariser = {
        text = _("Chapter Summariser"),
        sorting_hint = "tools",
        -- Rebuilt each time it opens, for the Stop and Read recap items.
        sub_item_table_func = function() return self:getPluginMenuItems() end,
    }
end

function M:getPluginMenuItems()
    local items = {
        {
            text = _("Summarise A Chapter"),
            keep_menu_open = true,
            callback = function() self:onChapterSummariserChooseChapter() end,
        },
        {
            text = _("Book Memory"),
            keep_menu_open = true,
            callback = function() self:openBookMemoryMenu() end,
        },
        {
            text = _("Summarise Previous Chapter"),
            keep_menu_open = true,
            callback = function() self:onChapterSummariserPreviousChapter() end,
        },
        {
            text = _("Summarise Page Range"),
            keep_menu_open = true,
            callback = function() self:onChapterSummariserPageRange() end,
        },
        {
            text = _("This Chapter So Far"),
            keep_menu_open = true,
            callback = function() self:onChapterSummariserThisChapterSoFar() end,
        },
        {
            text = _("Settings"),
            sub_item_table = self:getSettingsMenuItems(),
        },
    }
    local ready = self:getReadyRecap()
    if ready then
        table.insert(items, 1, {
            text = _("Read recap: ") .. tostring(ready.label),
            callback = ready.open,
        })
    end
    local running = self:getRunningDescription()
    if running then
        table.insert(items, 1, {
            text = _("Stop generating (") .. running .. ")",
            callback = function() self:stopBackgroundTask() end,
        })
    end
    return items
end

function M:getDetailedSummaryLengthLabel(value)
    value = value or self:getDetailedSummaryLength()
    if value == "short" then return _("Short (125–175 words)") end
    if value == "extended" then return _("Extended (400–450 words)") end
    return _("Standard (250–300 words)")
end

function M:getSettingsMenuItems()
    local lengths = {}
    for unused, value in ipairs({ "short", "standard", "extended" }) do
        lengths[#lengths + 1] = {
            text = self:getDetailedSummaryLengthLabel(value),
            radio = true,
            keep_menu_open = true,
            checked_func = function() return self:getDetailedSummaryLength() == value end,
            callback = function() self:setDetailedSummaryLength(value) end,
        }
    end
    local languages = {}
    for unused, choice in ipairs({
        { "book", _("Book's language") },
        { "english", _("Always English") },
    }) do
        languages[#languages + 1] = {
            text = choice[2],
            radio = true,
            keep_menu_open = true,
            checked_func = function() return self:getRecapLanguage() == choice[1] end,
            callback = function() self:setRecapLanguage(choice[1]) end,
        }
    end
    return {
        {
            text = _("API Key (Gemini)"),
            keep_menu_open = true,
            callback = function() self:editAPIKey() end,
        },
        {
            text = _("Detailed Summary Length"),
            sub_item_table = lengths,
        },
        {
            text = _("Recap Language"),
            sub_item_table = languages,
        },
    }
end

function M:editAPIKey()
    local dialog
    dialog = InputDialog:new{
        title = _("Gemini API Key"),
        input = self:getAPIKey(),
        input_hint = _("Google AI Studio API key"),
        text_type = "password",
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function() UIManager:close(dialog) end,
                },
                {
                    text = _("Save"),
                    is_enter_default = true,
                    callback = function()
                        local key = trimText(dialog:getInputText())
                        UIManager:close(dialog)
                        if key == "" then
                            showMessage(_("No API key entered. Your existing key was kept."))
                            return
                        end
                        self.settings:saveSetting("gemini_api_key", key)
                        self.settings:flush()
                        showMessage(_("API key saved."))
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function M:openBookMemoryMenu()
    local doc = self:getEPUBDocument()
    if not doc then return end
    local toc = self:getTOC(doc)
    if not toc then return end
    local story_entries = self:getStoryEntries(toc)
    if #story_entries == 0 then
        showMessage(_("I couldn't identify story chapters in this EPUB's table of contents."))
        return
    end

    local menu
    menu = stackedMenu{
        title = _("Book Memory"),
        item_table = {
            {
                text = _("Brief Chapter Summary"),
                callback = function()
                    -- Keep this menu underneath so the reader can return to it.
                    self:openQuickChapterNotes(doc, toc, story_entries)
                end,
            },
            {
                text = _("Chapter Progress List"),
                callback = function()
                    -- The text viewer opens above this menu; closing it returns here.
                    self:viewChapterCoverage(doc, toc, story_entries)
                end,
            },
            {
                text = _("Back"),
                callback = function() UIManager:close(menu) end,
            },
        },
        close_callback = function() UIManager:close(menu) end,
    }
    UIManager:show(menu)
end

function M:openQuickChapterNotes(doc, toc, story_entries)
    local book_key, record = self:getBookMemoryRecord(doc, toc)
    -- book_key is intentionally named: `_` is the gettext translation function.
    local current_index = self:getCurrentStoryIndex(doc, story_entries)
    if not current_index then
        showMessage(_("Your current chapter couldn't be identified, so no notes are shown."))
        return
    end

    local items = {}
    local menu
    for i = 1, current_index do
        local story_entry = story_entries[i]
        if not story_entry then break end
        local stored = self:getValidMemoryChapter(record, i, story_entry)
        if not stored then
            -- Keep the list chronological and spoiler-safe. Do not jump over a gap.
            break
        end
        local quick_note = self:getQuickChapterNote(stored)
        if quick_note ~= "" then
            local chapter_title = story_entry.title
            local chapter_note = quick_note
            items[#items + 1] = {
                text = chapter_title,
                callback = function()
                    -- Leave the chapter list underneath; Back from the viewer returns here.
                    self:viewQuickChapterNote(chapter_title, chapter_note)
                end,
            }
        end
    end

    if #items == 0 then
        showMessage(_("No brief summaries up to here yet. They appear as you make recaps."))
        return
    end

    items[#items + 1] = {
        text = _("Back"),
        callback = function() UIManager:close(menu) end,
    }

    local book_title = self:getBookTitle(doc, _("Book"))
    menu = stackedMenu{
        title = book_title .. " — " .. _("Brief Chapter Summary"),
        item_table = items,
        close_callback = function() UIManager:close(menu) end,
    }
    UIManager:show(menu)
end

function M:viewQuickChapterNote(chapter_title, quick_note)
    local text = quick_note
    UIManager:show(TextViewer:new{
        title = chapter_title .. " — " .. _("Brief Chapter Summary"),
        text = text,
    })
end

function M:viewChapterCoverage(doc, toc, story_entries)
    local book_key, record = self:getBookMemoryRecord(doc, toc)
    -- book_key is intentionally named: `_` is the gettext translation function.
    local lines = { _("Chapter Progress List"), "" }
    local memory_count, partial_count, saved_count = 0, 0, 0
    for i, story_entry in ipairs(story_entries) do
        local cache_key = self:getCacheKey(doc, story_entry)
        local has_memory = self:hasChapterMemory(record, i, story_entry)
        local has_partial_memory = not has_memory and self:getPartialMemoryChapter(record, i, story_entry) ~= nil
        local has_saved = self:hasSavedSummary(cache_key)
        if has_memory then memory_count = memory_count + 1 end
        if has_partial_memory then partial_count = partial_count + 1 end
        if has_saved then saved_count = saved_count + 1 end
        local labels = {}
        if has_memory then labels[#labels + 1] = _("Brief chapter summary") end
        if has_partial_memory then labels[#labels + 1] = _("Note pending") end
        if has_saved then labels[#labels + 1] = _("Saved recap") end
        if #labels == 0 then labels[#labels + 1] = _("Not processed") end
        lines[#lines + 1] = tostring(i) .. ". " .. story_entry.title .. " — " .. table.concat(labels, ", ")
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = tostring(memory_count) .. _(" chapters have a brief chapter summary.")
    if partial_count > 0 then
        lines[#lines + 1] = tostring(partial_count) .. _(" chapters have a note pending completion.")
    end
    lines[#lines + 1] = tostring(saved_count) .. _(" chapters have saved full recaps.")
    lines[#lines + 1] = ""
    lines[#lines + 1] = _("Brief summaries are short reminders. Full recaps are saved separately.")
    local book_title = self:getBookTitle(doc, _("Book"))
    UIManager:show(TextViewer:new{ title = book_title .. " — " .. _("Chapter Progress List"), text = table.concat(lines, "\n") })
end

-- Previous and Next chapter buttons for a story chapter's recap, or nil. Next
-- only reaches chapters already finished, never the one being read or beyond.
function M:getRecapButtons(entry, open_chapter)
    local doc = entry and self.ui and self.ui.document
    if not doc then return nil end
    local toc = self:getTOC(doc)
    if not toc then return nil end
    local story_entries = self:getStoryEntries(toc)
    local index
    for i, story_entry in ipairs(story_entries) do
        if story_entry.original_index == entry.original_index then index = i; break end
    end
    if not index then return nil end
    local current_index = self:getCurrentStoryIndex(doc, story_entries)
    return { {
        {
            text = _("◁ Previous chapter"),
            enabled = index > 1,
            callback = function() open_chapter(index - 1) end,
        },
        {
            text = _("Next chapter ▷"),
            enabled = current_index ~= nil and index + 1 < current_index,
            callback = function() open_chapter(index + 1) end,
        },
    } }
end

-- on_leave closes whatever was under the recap when moving to another chapter.
function M:displaySummary(chapter_title, book_title, summary, saved, entry, on_leave)
    local title = chapter_title .. " — " .. book_title
    local display_text = formatSummaryForReader(summary)
    if saved then
        display_text = display_text .. "\n\nSaved on this device."
    end
    local viewer
    local buttons = self:getRecapButtons(entry, function(story_index)
        UIManager:close(viewer)
        if on_leave then on_leave() end
        self:openStoryRecap(story_index)
    end)
    viewer = TextViewer:new{
        title = title,
        text = display_text,
        buttons_table = buttons,
        add_default_buttons = buttons and true or nil,
    }
    UIManager:show(viewer)
end

-- Opens one story chapter's saved recap, or makes it if there isn't one.
function M:openStoryRecap(story_index)
    local doc = self:getEPUBDocument()
    if not doc then return end
    local toc = self:getTOC(doc)
    if not toc then return end
    local story_entries = self:getStoryEntries(toc)
    local entry = story_entries[story_index]
    if not entry then return end
    local end_xpointer = self:findStoryEndBoundary(doc, story_entries, story_index)
    local chapter_text, err = self:extractChapterText(doc, entry, end_xpointer)
    if not chapter_text then
        showMessage(err)
        return
    end

    -- A valid saved recap opens immediately: no Gemini request and no extra
    -- choice menu. A stale recap is removed before the normal generation path.
    local cache_key = self:getCacheKey(doc, entry)
    local cached = self:getCachedSummary(cache_key, fingerprintText(chapter_text))
    if cached then
        self:displaySummary(entry.title, self:getBookTitle(doc), cached.summary, true, entry)
        return
    end
    if self.summary_cache and self.summary_cache[cache_key] then
        self:removeCachedSummary(cache_key)
    end

    -- The regular memory-aware path keeps Book Memory chronological and can
    -- reuse saved recaps for earlier chapters without another API request.
    self:summariseSelectedChapter(doc, toc, entry, chapter_text, story_entries, story_index)
end

function M:showCachedSummaryMenu(cached, chapter_title, book_title, regenerate_callback, cache_key, entry)
    local menu
    menu = stackedMenu{
        title = _("Saved summary"),
        item_table = {
            {
                text = _("View Saved Summary"),
                callback = function()
                    -- Keep the choice menu below the reader view for natural Back navigation.
                    self:displaySummary(chapter_title, book_title, cached.summary, true, entry,
                        function() UIManager:close(menu) end)
                end,
            },
            {
                text = _("Generate Again"),
                callback = function()
                    UIManager:close(menu)
                    regenerate_callback()
                end,
            },
            {
                text = _("Delete Saved Summary"),
                callback = function()
                    self:confirmDeleteSavedSummary(cache_key, chapter_title, function()
                        UIManager:close(menu)
                    end)
                end,
            },
            {
                text = _("Back"),
                callback = function() UIManager:close(menu) end,
            },
        },
        close_callback = function() UIManager:close(menu) end,
    }
    UIManager:show(menu)
end

-- Asks first, then removes only this chapter's saved recap. Book Memory is
-- stored separately and is not touched, so Previous Chapter keeps working.
function M:confirmDeleteSavedSummary(cache_key, chapter_title, on_deleted)
    UIManager:show(ConfirmBox:new{
        text = _("Delete the saved summary for “") .. tostring(chapter_title) .. _("”?"),
        ok_text = _("Delete"),
        ok_callback = function()
            local ok = self:removeCachedSummary(cache_key)
            if not ok then
                showMessage(_("KOReader could not delete the saved summary. Please try again."))
                return
            end
            if on_deleted then on_deleted() end
            showMessage(_("Saved summary deleted."))
        end,
    })
end

function M:openChapterPicker(toc)
    local items = {}
    local picker_doc = self.ui and self.ui.document
    local story_entries = self:getStoryEntries(toc)
    local story_index_by_original = {}
    for story_index, story_entry in ipairs(story_entries) do
        story_index_by_original[story_entry.original_index] = story_index
    end

    -- Use the reader's current bookmark to identify the story chapter. This
    -- reuses the same XPointer comparison logic used by the reading-position
    -- features, and does not extract text or make an API request.
    local current_story_index
    if picker_doc and #story_entries > 0 then
        current_story_index = self:getCurrentStoryIndex(picker_doc, story_entries)
    end
    local current_story_entry = current_story_index and story_entries[current_story_index] or nil
    local current_original_index = current_story_entry and current_story_entry.original_index or nil
    local current_chapter_subtitle
    if current_story_entry then
        current_chapter_subtitle = _("Currently Reading: ") .. current_story_entry.title
    else
        current_chapter_subtitle = _("Current chapter could not be identified")
    end

    local memory_record
    if picker_doc then
        local book_key, record = self:getBookMemoryRecord(picker_doc, toc)
        -- book_key is intentionally named: `_` is the gettext translation function.
        memory_record = record
    end

    for toc_position, entry in ipairs(toc) do
        local indent = string.rep("    ", math.max(0, entry.depth - 1))
        local page_suffix = entry.page and ("  ·  p. " .. tostring(entry.page)) or ""
        local status = {}
        local story_index = story_index_by_original[entry.original_index]
        local current_marker = entry.original_index == current_original_index and "[Current] " or ""
        if picker_doc and self:hasSavedSummary(self:getCacheKey(picker_doc, entry)) then
            status[#status + 1] = "[Recap]"
        end
        if picker_doc and story_index then
            if self:hasChapterMemory(memory_record, story_index, story_entries[story_index]) then
                status[#status + 1] = "[Memory]"
            end
        end
        local status_suffix = #status > 0 and ("  " .. table.concat(status, " ")) or ""
        if current_marker ~= "" then items.current = #items + 1 end
        table.insert(items, {
            text = indent .. current_marker .. entry.title .. page_suffix .. status_suffix,
            callback = function()
                local doc = self:getEPUBDocument()
                if not doc then return end
                local current_toc = self:getTOC(doc)
                if not current_toc then return end

                local selected_index
                for i, candidate in ipairs(current_toc) do
                    if candidate.original_index == entry.original_index then
                        selected_index = i
                        break
                    end
                end
                if not selected_index then
                    showMessage(_("The EPUB table of contents changed. Please open the chapter picker again."))
                    return
                end

                local start_entry = current_toc[selected_index]
                local current_story_entries = self:getStoryEntries(current_toc)
                local selected_story_index
                for i, story_entry in ipairs(current_story_entries) do
                    if story_entry.original_index == start_entry.original_index then
                        selected_story_index = i
                        break
                    end
                end
                local end_xpointer
                if selected_story_index then
                    end_xpointer = self:findStoryEndBoundary(doc, current_story_entries, selected_story_index)
                else
                    end_xpointer = self:findEndBoundary(doc, current_toc, selected_index)
                end
                local chapter_text, err = self:extractChapterText(doc, start_entry, end_xpointer)
                if not chapter_text then
                    showMessage(err)
                    return
                end
                self:summariseSelectedChapter(doc, current_toc, start_entry, chapter_text,
                    current_story_entries, selected_story_index)
            end,
        })
    end

    local menu
    items[#items + 1] = {
        text = _("Back"),
        callback = function() UIManager:close(menu) end,
    }

    menu = Menu:new{
        -- No Q, W, E… boxes on devices with a keyboard.
        is_enable_shortcut = false,
        title = _("Summarise A Chapter"),
        subtitle = current_chapter_subtitle,
        item_table = items,
        width = math.floor(Device.screen:getWidth() * 0.94),
        close_callback = function() UIManager:close(menu) end,
    }
    UIManager:show(menu)
end

function M:onChapterSummariserChooseChapter()
    local doc = self:getEPUBDocument()
    if not doc then return end
    local toc = self:getTOC(doc)
    if not toc then return end
    self:openChapterPicker(toc)
end

function M:onChapterSummariserPreviousChapter()
    local doc = self:getEPUBDocument()
    if not doc then return end
    local toc = self:getTOC(doc)
    if not toc then return end

    local story_entries = self:getStoryEntries(toc)
    if #story_entries == 0 then
        showMessage(_("I couldn't identify story chapters in this EPUB's table of contents."))
        return
    end

    -- Resolve the chapter containing the current reading position, then move
    -- exactly one story entry backwards. This deliberately uses the same
    -- chapter sequence and XPointer boundaries as the other spoiler-safe tools.
    local current_story_index = self:getCurrentStoryIndex(doc, story_entries)
    if not current_story_index or not story_entries[current_story_index] then
        showMessage(_("I couldn't identify your current chapter. Open a story chapter and try again.")
            .. "\n\n" .. self:describeFirstStoryChapter(story_entries))
        return
    end
    if current_story_index <= 1 then
        showMessage(_("You're in the first chapter. There is no previous chapter to summarise."))
        return
    end

    self:openStoryRecap(current_story_index - 1)
end

function M:onChapterSummariserBriefChapterSummary()
    local doc = self:getEPUBDocument()
    if not doc then return end
    local toc = self:getTOC(doc)
    if not toc then return end
    local story_entries = self:getStoryEntries(toc)
    if #story_entries == 0 then
        showMessage(_("I couldn't identify story chapters in this EPUB's table of contents."))
        return
    end
    self:openQuickChapterNotes(doc, toc, story_entries)
end

function M:onChapterSummariserThisChapterSoFar()
    local doc = self:getEPUBDocument()
    if not doc then return end
    local toc = self:getTOC(doc)
    if not toc then return end
    local story_entries = self:getStoryEntries(toc)
    if #story_entries == 0 then
        showMessage(_("I couldn't identify story chapters in this EPUB's table of contents."))
        return
    end
    self:openThisChapterSoFar(doc, toc, story_entries)
end

return M
