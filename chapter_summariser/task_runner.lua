-- Chapter Summariser: running Gemini work in the background.
--
-- Every feature that talks to Gemini goes through runGeminiTask, so Wi-Fi
-- handling, the "already in progress" lock and the progress/cancel screen
-- behave the same everywhere and only need fixing in one place.

local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local GeminiClient = require("chapter_summariser/gemini_client")
local logger = require("logger")
local _ = require("gettext")
local common = require("chapter_summariser/common")
local showMessage = common.showMessage

local BUSY_MESSAGE = _("A Gemini operation is already in progress. Please wait for it to finish.")
local RUNNING_MESSAGE = _("A recap is already being generated. Wait for it, or stop it from the Chapter Summariser menu.")

local POLL_SECONDS = 1
local POLL_LIMIT = 210 -- curl stops itself at 180 s

-- Shared by every copy of the plugin: KOReader makes a new one for each book
-- opened, and a background recap carries on when the book is closed.
local running -- the background task, or nil
local ready -- a finished recap not opened yet: { label = ..., open = function() }
local latest -- the newest copy of the plugin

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
    prompt = self:getLanguageInstruction() .. prompt
    local background = running ~= nil and running.resuming
    local state = self.busy_state
    local attempt = state and state.answered == 0 and state.attempt or 1
    while true do
        local text, err, metadata
        if background then
            -- Hands the request to the driver below, which resumes with the reply.
            text, err, metadata = coroutine.yield({ api_key = api_key, prompt = prompt })
        else
            text, err, metadata = GeminiClient.generate(api_key, self.model, prompt)
        end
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
        if background then
            coroutine.yield({ wait = wait, attempt = attempt + 1 })
        else
            pause(wait)
        end
        attempt = attempt + 1
    end
end

local function busyNotice(wait, attempt)
    return _("Google is busy. Trying again in ") .. wait .. _(" s (try ") .. attempt
        .. _(" of ") .. (#BUSY_WAITS + 1) .. _(").")
end

-- True (and tells the reader) when another Gemini task is still running.
function M:isGeminiBusy()
    if running then
        showMessage(RUNNING_MESSAGE)
        return true
    end
    if self.request_in_progress then
        showMessage(BUSY_MESSAGE)
        return true
    end
    return false
end

-- Background tasks -------------------------------------------------------
-- The task's code runs as a coroutine inside KOReader. Each time it needs
-- Gemini it pauses; curl runs on its own and is checked once a second, so the
-- reader can carry on. KOReader is only busy for the moments in between.

function M:rememberInstance()
    latest = self
end

local function release(job)
    running = nil
    UIManager:allowStandby()
    return job
end

-- Gives the finished task's result to on_done, or says it was stopped.
local function finish(job, completed, result)
    release(job)
    local task, owner = job.task, job.owner
    if not completed then
        local message = task.interrupted
        if type(message) == "function" then message = message(result) end
        showMessage(message)
        return
    end
    owner.finishing = job
    local ok, err = pcall(task.on_done, result)
    owner.finishing = nil
    if not ok then
        logger.warn("ChapterSummariser: " .. task.log_label .. " could not finish:", tostring(err))
        showMessage(task.start_failed .. tostring(err))
    end
end

local advance

local function poll(job)
    if running ~= job then return end
    local done, text, err, metadata = GeminiClient.poll(job.request)
    if not done then
        if os.time() > job.deadline then
            GeminiClient.cancel(job.request)
            job.request = nil
            return advance(job, nil, "The Gemini request did not complete in time. No retry was made.")
        end
        return UIManager:scheduleIn(POLL_SECONDS, function() poll(job) end)
    end
    job.request = nil
    advance(job, text, err, metadata)
end

-- Runs the task until it next needs a reply or a pause, or ends.
function advance(job, ...)
    local owner = job.owner
    -- Save into the newest copy's records, so nothing it has saved is lost.
    if latest and latest ~= owner then
        owner.settings, owner.cache_settings, owner.summary_cache = latest.settings, latest.cache_settings, latest.summary_cache
        owner.memory_settings, owner.book_memories = latest.memory_settings, latest.book_memories
    end
    job.resuming = true
    local ok, first, second = coroutine.resume(job.co, ...)
    job.resuming = false
    if not ok then
        release(job)
        logger.warn("ChapterSummariser: " .. job.task.log_label .. " exception:", debug.traceback(job.co, tostring(first)))
        showMessage(job.task.start_failed .. tostring(first))
        return
    end
    if coroutine.status(job.co) == "dead" then return finish(job, first, second) end

    local want = first
    if want.wait then
        job.busy = want.attempt
        return UIManager:scheduleIn(want.wait, function()
            if running == job then advance(job) end
        end)
    end
    job.busy = nil
    local request, err = GeminiClient.start(want.api_key, owner.model, want.prompt)
    if not request then
        return UIManager:scheduleIn(0, function()
            if running == job then advance(job, nil, err) end
        end)
    end
    job.request, job.deadline = request, os.time() + POLL_LIMIT
    UIManager:scheduleIn(POLL_SECONDS, function() poll(job) end)
end

function M:startBackgroundTask(task)
    local doc = self.ui and self.ui.document
    local job = { task = task, owner = self, label = task.label, file = doc and doc.file }

    -- Same contract as the blocking background(): returns completed, result.
    -- Stopping returns false, so a catch-up can still save finished chapters.
    local function background(unused, work, step)
        job.step = step
        local inner = coroutine.create(work)
        local ok, value = coroutine.resume(inner)
        while ok and coroutine.status(inner) ~= "dead" do
            local reply = { coroutine.yield(value) }
            if reply[1] == "stop" then return false end
            ok, value = coroutine.resume(inner, reply[1], reply[2], reply[3])
        end
        if not ok then
            logger.warn("ChapterSummariser: " .. task.log_label .. " exception:", tostring(value))
            return true, { ok = false, error = tostring(value) }
        end
        return true, value
    end

    job.co = coroutine.create(function()
        if task.run then return task.run(background) end
        return background(task.progress_text, task.work)
    end)
    running = job
    UIManager:preventStandby()
    UIManager:show(InfoMessage:new{ text = _("Generating recap. Carry on reading."), timeout = 3 })
    advance(job)
end

function M:stopBackgroundTask()
    local job = running
    if not job then return end
    if job.request then
        GeminiClient.cancel(job.request)
        job.request = nil
    end
    advance(job, "stop")
end

-- "Chapter 5, 2 of 4" while a task runs, or nil.
function M:getRunningDescription()
    if not running then return nil end
    local parts = { running.label }
    if running.step then parts[#parts + 1] = running.step end
    if running.busy then
        parts[#parts + 1] = _("Google busy, try ") .. running.busy .. _(" of ") .. (#BUSY_WAITS + 1)
    end
    return table.concat(parts, ", ")
end

function M:getReadyRecap()
    return ready
end

--[[
Shows a finished recap. open(plugin, same_book) puts it on screen. After a
background task the reader may be mid-page, so they are asked first.
]]
function M:presentRecap(open)
    local job = self.finishing
    if not job then return open(self, true) end
    local recap = { label = job.label }
    recap.open = function()
        if ready == recap then ready = nil end
        local plugin = latest or self
        local doc = plugin.ui and plugin.ui.document
        open(plugin, doc ~= nil and doc.file == job.file)
    end
    ready = recap
    UIManager:show(ConfirmBox:new{
        text = _("Recap ready: ") .. tostring(job.label),
        ok_text = _("Read now"),
        cancel_text = _("Later"),
        ok_callback = recap.open,
    })
end

--[[
Run one Gemini task. Where curl is available it runs while the reader carries
on; otherwise in a background process behind KOReader's cancellable progress
screen.

    task.label           what is being made, for the menu and "Recap ready"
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
        if GeminiClient.canRunInBackground and GeminiClient.canRunInBackground() then
            return self:startBackgroundTask(task)
        end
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
