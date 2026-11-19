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

function M:callGemini(api_key, prompt)
    return GeminiClient.generate(api_key, self.model, prompt)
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
            local trap_ok, completed, result = pcall(function()
                return Trapper:dismissableRunInSubprocess(function()
                    local work_ok, work_result = xpcall(task.work, debug.traceback)
                    if not work_ok then
                        logger.warn("ChapterSummariser: " .. task.log_label .. " exception:", tostring(work_result))
                        return { ok = false, error = tostring(work_result) }
                    end
                    return work_result
                end, task.progress_text)
            end)

            -- Always released here, whatever happened above.
            self.request_in_progress = false

            if not trap_ok then
                logger.warn("ChapterSummariser: could not start " .. task.log_label .. ":", tostring(completed))
                showMessage(task.start_failed .. tostring(completed))
                return
            end
            if not completed then
                showMessage(task.interrupted)
                return
            end
            task.on_done(result)
        end)
    end)
end

return M
