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
--
-- The background task cannot change the progress screen. So when the busy
-- reply is to the task's first request, nothing would be lost by ending the
-- task: it hands the wait back to runGeminiTask, which says Google is busy
-- and starts the task again. After an earlier request has succeeded (a very
-- long chapter sent in sections), it waits here instead, so nothing already
-- received is requested twice.
function M:callGemini(api_key, prompt)
    local state = self.busy_state
    local attempt = state and state.answered == 0 and state.attempt or 1
    while true do
        local text, err, metadata = GeminiClient.generate(api_key, self.model, prompt)
        local status = type(metadata) == "table" and metadata.http_status or nil
        if text or not BUSY_STATUS[status] then
            if text and state then state.answered = state.answered + 1 end
            return text, err, metadata
        end
        local wait = BUSY_WAITS[attempt]
        if not wait then
            return nil, tostring(err) .. " " .. _("The plugin tried 4 times over about 2 minutes. Please try again in a few minutes."), metadata
        end
        logger.warn("ChapterSummariser: Gemini busy (HTTP " .. tostring(status) .. "); trying again in " .. wait .. " s")
        if state and state.answered == 0 then
            state.hand_back = wait
            return nil, err, metadata
        end
        pause(wait)
        attempt = attempt + 1
    end
end

local function busyNotice(wait, attempt)
    return _("Google is busy. Trying again in ") .. wait .. _(" s (try ") .. attempt
        .. _(" of ") .. (#BUSY_WAITS + 1) .. _(").")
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
                local attempt, wait, shown = 1, nil, progress_text
                while true do
                    local completed, result = Trapper:dismissableRunInSubprocess(function()
                        -- Waiting here means a tap stops the wait too.
                        if wait then pause(wait) end
                        self.busy_state = { attempt = attempt, answered = 0 }
                        local work_ok, work_result = xpcall(work, debug.traceback)
                        local hand_back = self.busy_state.hand_back
                        self.busy_state = nil
                        if not work_ok then
                            logger.warn("ChapterSummariser: " .. task.log_label .. " exception:", tostring(work_result))
                            return { ok = false, error = tostring(work_result) }
                        end
                        if hand_back then return { busy_wait = hand_back } end
                        return work_result
                    end, shown)
                    if not (completed and type(result) == "table" and result.busy_wait) then
                        return completed, result
                    end
                    wait, attempt = result.busy_wait, attempt + 1
                    shown = progress_text .. "\n\n" .. busyNotice(wait, attempt)
                    if not progress_text:find("Tap to stop", 1, true) then
                        shown = shown .. "\n" .. _("Tap to stop.")
                    end
                end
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
