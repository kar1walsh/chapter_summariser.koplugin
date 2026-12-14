-- Minimal fake KOReader, enough to drive Chapter Summariser end to end.
-- LOG collects everything observable: messages, screens, Gemini prompts, saved data.
LOG = {}
local function log(kind, data) LOG[#LOG + 1] = { kind = kind, data = data } end
CONFIG = { online = "yes", dismiss = false, gemini = nil }

local function class(base)
    base = base or {}
    base.__index = base
    function base:extend(o) o = o or {}; o.__index = o; return setmetatable(o, self) end
    function base:new(o) o = o or {}; setmetatable(o, self); if o.init then o:init() end; return o end
    return base
end

local loaded = {}
local function def(name, value) package.preload[name] = function() return value end end

def("gettext", function(s) return s end)
def("logger", { info = function() end, warn = function(...) log("logwarn", select(1, ...)) end,
                dbg = function() end, err = function() end })
def("json", dofile(HARNESS_LIB .. "/json.lua"))
def("dispatcher", { registerAction = function(_, id, def) log("action", id .. "=" .. def.event) end })
def("datastorage", { getSettingsDir = function() return "/fake/settings" end })
def("device", { isKindle = function() return false end,
                screen = { getWidth = function() return 1000 end } })
def("ffi/util", { sleep = function(seconds) log("sleep", seconds) end })
def("lfs", { attributes = function(path) return { size = 12345, modification = CONFIG.mtime or 1700000000 } end })

local SETTINGS_STORE = {}
SETTINGS_STORE_REF = SETTINGS_STORE
local LuaSettings = {}
function LuaSettings:open(path)
    SETTINGS_STORE[path] = SETTINGS_STORE[path] or {}
    return setmetatable({ path = path, data = SETTINGS_STORE[path] }, { __index = LuaSettings })
end
function LuaSettings:readSetting(k, default)
    local v = self.data[k]
    if v == nil then return default end
    return v
end
function LuaSettings:saveSetting(k, v) self.data[k] = v end
function LuaSettings:flush() log("flush", self.path) end
def("luasettings", LuaSettings)

local Widget = class()
local WidgetContainer = Widget:extend{}
def("ui/widget/container/widgetcontainer", WidgetContainer)

local InfoMessage = Widget:extend{ kind = "InfoMessage" }
local TextViewer = Widget:extend{ kind = "TextViewer" }
local Menu = Widget:extend{ kind = "Menu" }
local InputDialog = Widget:extend{ kind = "InputDialog" }
local ConfirmBox = Widget:extend{ kind = "ConfirmBox" }
local MultiInputDialog = Widget:extend{ kind = "MultiInputDialog" }
function Menu:onMenuSelect(item)
    if item.callback then item.callback() end
    if self.close_callback then self.close_callback() end
end
function MultiInputDialog:getFields() return CONFIG.fields or {} end
function MultiInputDialog:onShowKeyboard() end
function InputDialog:getInputText() return CONFIG.input_text or "" end
function InputDialog:onShowKeyboard() end
def("ui/widget/infomessage", InfoMessage)
def("ui/widget/textviewer", TextViewer)
def("ui/widget/menu", Menu)
def("ui/widget/inputdialog", InputDialog)
def("ui/widget/confirmbox", ConfirmBox)
def("ui/widget/multiinputdialog", MultiInputDialog)

SHOWN = {}
def("ui/uimanager", {
    show = function(_, w)
        SHOWN[#SHOWN + 1] = w
        local summary = { kind = w.kind, text = w.text, title = w.title, subtitle = w.subtitle }
        if w.item_table then
            summary.items = {}
            for i, it in ipairs(w.item_table) do summary.items[i] = it.text end
        end
        log("show", summary)
    end,
    close = function(_, w) log("close", w and w.kind) end,
    scheduleIn = function(_, _, fn) SCHEDULED[#SCHEDULED + 1] = fn end,
    preventStandby = function() STANDBY = STANDBY + 1 end,
    allowStandby = function() STANDBY = STANDBY - 1 end,
})
SCHEDULED, STANDBY, CANCELLED = {}, 0, 0
-- Runs what the plugin scheduled, one tick at a time.
function runScheduled(ticks)
    for _ = 1, ticks or 100 do
        local fn = table.remove(SCHEDULED, 1)
        if not fn then return end
        fn()
    end
end

PENDING_ONLINE = {}
def("ui/network/manager", {
    runWhenOnline = function(_, cb)
        if CONFIG.online == "yes" then cb()
        else log("wifi", "callback dropped (offline / prompt declined)"); PENDING_ONLINE[#PENDING_ONLINE + 1] = cb end
    end,
})
def("ui/trapper", {
    wrap = function(_, fn) fn() end,
    dismissableRunInSubprocess = function(_, fn, text)
        log("progress", text)
        local dismiss = CONFIG.dismiss
        if type(dismiss) == "function" then dismiss = dismiss(text) end
        if dismiss then return false end
        return true, fn()
    end,
})

-- Fake Gemini: records each prompt and answers from CONFIG.gemini(prompt, n).
GEMINI_CALLS = 0
local FakeGemini = {
    generate = function(api_key, model, prompt, ...)
        GEMINI_CALLS = GEMINI_CALLS + 1
        log("gemini", { model = model, key = api_key, prompt = prompt })
        return CONFIG.gemini(prompt, GEMINI_CALLS)
    end,
    -- Background requests: only when a test turns CONFIG.background on.
    canRunInBackground = function() return CONFIG.background == true end,
    start = function(api_key, model, prompt)
        GEMINI_CALLS = GEMINI_CALLS + 1
        log("gemini", { model = model, key = api_key, prompt = prompt })
        return { prompt = prompt, n = GEMINI_CALLS }
    end,
    poll = function(job)
        if CONFIG.hold then return false end
        return true, CONFIG.gemini(job.prompt, job.n)
    end,
    cancel = function() CANCELLED = CANCELLED + 1 end,
}
package.loaded["gemini_client"] = FakeGemini
package.loaded["chapter_summariser/gemini_client"] = FakeGemini

-- Fake EPUB: a plain string; an XPointer is "xp:<byte offset>". 500 bytes per page.
PAGE = 500
function makeDoc(text, toc_spec)
    local doc = { file = "/books/Test Book.epub", text = text, pos = 0 }
    local function off(xp) return tonumber(xp:match("^xp:(%d+)$")) end
    function doc:getToc()
        local toc = {}
        for i, t in ipairs(toc_spec) do
            toc[i] = { title = t.title, xpointer = "xp:" .. t.off, page = math.floor(t.off / PAGE) + 1, depth = t.depth or 1 }
        end
        return toc
    end
    function doc:getXPointer() return "xp:" .. self.pos end
    function doc:gotoXPointer(xp) self.pos = off(xp) end
    function doc:gotoPos(p) self.pos = math.min(p, #self.text) end
    function doc:compareXPointers(a, b)
        local x, y = off(a), off(b)
        if x < y then return 1 elseif x == y then return 0 else return -1 end
    end
    function doc:getTextFromXPointers(a, b)
        self.pos = 999999999 -- extraction moves the position; the plugin must restore it
        return self.text:sub(off(a) + 1, off(b))
    end
    function doc:getPageCount() return math.ceil(#self.text / PAGE) end
    function doc:getPageXPointer(p)
        if p > self:getPageCount() then return "xp:" .. #self.text end
        return "xp:" .. ((p - 1) * PAGE)
    end
    function doc:getPageFromXPointer(xp) return math.floor(off(xp) / PAGE) + 1 end
    function doc:isXPointerInDocument(xp) local o = off(xp); return o ~= nil and o <= #self.text end
    return doc
end
