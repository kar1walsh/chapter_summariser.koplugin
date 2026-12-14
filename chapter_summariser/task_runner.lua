-- Chapter Summariser: running Gemini work in the background.
--
-- Every feature that talks to Gemini goes through runGeminiTask, so Wi-Fi
-- handling, the "already in progress" lock and the progress/cancel screen
-- behave the same everywhere and only need fixing in one place.

local GeminiClient = require("chapter_summariser/gemini_client")
local logger = require("logger")
local _ = require("gettext")
local common = require("chapter_summariser/common")
local showMessage = common.showMessage

local BUSY_MESSAGE = _("A Gemini operation is already in progress. Please wait for it to finish.")

local M = {}

-- Google replies with these codes when it is busy or briefly unavailable
-- ("spikes in demand"). Such a reply means the request was not processed,
-- so trying the same request again cannot cost anything extra.
-- Deliberately NOT retried: timeouts and dropped connections (Google may
-- already have done the work), quota errors (429), and anything else.
local BUSY_STATUS = { [500] = true, [502] = true, [503] = true, [504] = true }
local BUSY_WAITS = { 10, 30, 60 } -- seconds before each new attempt

local function pause(seconds)
    local ok, ffiutil = pcall(require, "ffi/util")
    if ok and ffiutil and ffiutil.sleep then
        ffiutil.sleep(seconds)
    else
        os.execute("sleep " .. tonumber(seconds))
    end
end

-- Runs inside the background task. Tries again, after a pause, only when
-- Google said it was busy.
function M:callGemini(api_key, prompt)
    local attempt = 1
    while true do
        local text, err, metadata = GeminiClient.generate(api_key, self.model, prompt)
        local status = type(metadata) == "table" and metadata.http_status or nil
        if text or not BUSY_STATUS[status] then
            return text, err, metadata
        end
        local wait = BUSY_WAITS[attempt]
        if not wait then
            return nil, tostring(err) .. " " .. _("The plugin tried 4 times over about 2 minutes. Please try again in a few minutes."), metadata
        end
        logger.warn("ChapterSummariser: Gemini busy (HTTP " .. tostring(status) .. "); trying again in " .. wait .. " s")
        pause(wait)
        attempt = attempt + 1
    end
end

-- True (and tells the reader) when another Gemini task is still running.
function M:isGeminiBusy()
    if self.request_in_progress then
        showMessage(BUSY_MESSAGE)
        return true
    end
    return false
end

--[[
Run one Gemini task in a background process with KOReader's cancellable
progress screen.

    task.progress_text   text on the progress screen
    task.work            function run in the background; returns a result table
    task.log_label       name used in crash.log if work raises an error
    task.start_failed    message prefix if KOReader cannot start the task
    task.interrupted     message if the reader cancels the progress screen
    task.on_done         function(result) run afterwards with work's result
    task.run             optional, in place of progress_text and work: a
                         function(background) that runs several background
                         steps one after another. background(progress_text, work)
                         returns completed, result. Whatever run does between
                         steps (such as saving) is kept if a later step is
                         cancelled. run returns completed, result.

task.interrupted may also be a function(result) returning the message.

If work raises an error, on_done receives { ok = false, error = <details> }.

The busy lock is taken only once KOReader is online and the task really
starts. KOReader silently drops the callback when Wi-Fi is declined, fails
to connect, or has no internet, so taking the lock any earlier would leave
it stuck and every later request would say "already in progress" until
KOReader was restarted (the v2.0.0 bug).
]]
function M:runGeminiTask(task)
    if self:isGeminiBusy() then return end
    local NetworkMgr = require("ui/network/manager")
    local Trapper = require("ui/trapper")

    NetworkMgr:runWhenOnline(function()
        -- Re-check: two requests may both have been waiting for Wi-Fi.
        if self:isGeminiBusy() then return end
        self.request_in_progress = true

        Trapper:wrap(function()
            local function background(progress_text, work)
                return Trapper:dismissableRunInSubprocess(function()
                    local work_ok, work_result = xpcall(work, debug.traceback)
                    if not work_ok then
                        logger.warn("ChapterSummariser: " .. task.log_label .. " exception:", tostring(work_result))
                        return { ok = false, error = tostring(work_result) }
                    end
                    return work_result
                end, progress_text)
            end
            local trap_ok, completed, result = pcall(function()
                if task.run then return task.run(background) end
                return background(task.progress_text, task.work)
            end)

            -- Always released here, whatever happened above.
            self.request_in_progress = false

            if not trap_ok then
                logger.warn("ChapterSummariser: could not start " .. task.log_label .. ":", tostring(completed))
                showMessage(task.start_failed .. tostring(completed))
                return
            end
            if not completed then
                local message = task.interrupted
                if type(message) == "function" then message = message(result) end
                showMessage(message)
                return
            end
            task.on_done(result)
        end)
    end)
end

return M
