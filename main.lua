-- Chapter Summariser for KOReader
-- https://github.com/kar1walsh/chapter_summariser.koplugin
--
-- This file sets the plugin up. The work is split across chapter_summariser/:
--   common.lua       shared settings and small text helpers
--   storage.lua      saved settings, recaps and Book Memory on the device
--   chapters.lua     finding chapters and extracting their text (spoiler-critical)
--   prompts.lua      the instructions sent to Gemini
--   task_runner.lua  running Gemini work in the background (Wi-Fi + busy lock)
--   recaps.lua       detailed chapter recaps and This Chapter So Far
--   page_range.lua   Summarise Page Range (temporary, up to the current page)
--   book_memory.lua  spoiler-safe chronological Book Memory (spoiler-critical)
--   menus.lua        menus, screens and gesture actions
--   gemini_client.lua  the network request to Google (Kindle-tested; do not change lightly)

local Dispatcher = require("dispatcher")
local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

local ChapterSummariser = WidgetContainer:extend{
    name = "chapter_summariser",
    is_doc_only = true,
    settings_file = DataStorage:getSettingsDir() .. "/chapter_summariser.lua",
    cache_file = DataStorage:getSettingsDir() .. "/chapter_summariser_cache.lua",
    memory_file = DataStorage:getSettingsDir() .. "/chapter_summariser_memory.lua",
    model = "gemini-3.5-flash-lite",
    version = "2.3.0",
}

-- Each part adds its functions to the plugin. A name may only be defined once,
-- so two parts can never silently replace each other's functions.
for unused, part in ipairs({
    "storage", "chapters", "prompts", "task_runner", "recaps", "page_range", "book_memory", "menus",
}) do
    for name, fn in pairs(require("chapter_summariser/" .. part)) do
        assert(rawget(ChapterSummariser, name) == nil,
            "Chapter Summariser: " .. name .. " is defined twice (" .. part .. ".lua)")
        ChapterSummariser[name] = fn
    end
end

function ChapterSummariser:init()
    self.request_in_progress = false
    self.settings = LuaSettings:open(self.settings_file)
    -- Summary content is stored separately from the API key/settings file.
    self.cache_settings = LuaSettings:open(self.cache_file)
    self.summary_cache = self.cache_settings:readSetting("summaries", {})
    if type(self.summary_cache) ~= "table" then self.summary_cache = {} end
    -- Story memory is kept separately from API settings and saved recaps.
    self.memory_settings = LuaSettings:open(self.memory_file)
    self.book_memories = self.memory_settings:readSetting("books", {})
    if type(self.book_memories) ~= "table" then self.book_memories = {} end
    self:rememberInstance()
    self:onDispatcherRegisterActions()
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end
end

function ChapterSummariser:onDispatcherRegisterActions()
    -- These action IDs must never change: readers' saved gestures point at them.
    Dispatcher:registerAction("chapter_summariser_choose_chapter", {
        category = "none",
        event = "ChapterSummariserChooseChapter",
        title = _("Summarise A Chapter"),
        reader = true,
    })
    Dispatcher:registerAction("chapter_summariser_brief_chapter_summary", {
        category = "none",
        event = "ChapterSummariserBriefChapterSummary",
        title = _("Brief Chapter Summary"),
        reader = true,
    })
    Dispatcher:registerAction("chapter_summariser_this_chapter_so_far", {
        category = "none",
        event = "ChapterSummariserThisChapterSoFar",
        title = _("This Chapter So Far"),
        reader = true,
    })
    Dispatcher:registerAction("chapter_summariser_previous_chapter", {
        category = "none",
        event = "ChapterSummariserPreviousChapter",
        title = _("Summarise Previous Chapter"),
        reader = true,
    })
    Dispatcher:registerAction("chapter_summariser_page_range", {
        category = "none",
        event = "ChapterSummariserPageRange",
        title = _("Summarise Page Range"),
        reader = true,
    })
end

return ChapterSummariser
