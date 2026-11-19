-- Chapter Summariser: running Gemini work in the background.

local Device = require("device")
local GeminiClient = require("chapter_summariser/gemini_client")
local logger = require("logger")
local _ = require("gettext")
local common = require("chapter_summariser/common")
local showMessage = common.showMessage

local M = {}

local function isKindleDevice()
    local ok, result = pcall(Device.isKindle, Device)
    return ok and result == true
end

function M:callGemini(api_key, prompt)
    return GeminiClient.generate(api_key, self.model, prompt, isKindleDevice())
end

function M:checkGeminiConnection()
    local api_key = self:getAPIKey()
    if api_key == "" then
        showMessage(_("Add your Gemini API key first. This connection check does not generate text."))
        return
    end
    if self.request_in_progress then
        showMessage(_("Another Chapter Summariser operation is already in progress."))
        return
    end

    local NetworkMgr = require("ui/network/manager")
    local Trapper = require("ui/trapper")
    self.request_in_progress = true

    NetworkMgr:runWhenOnline(function()
        Trapper:wrap(function()
            local trap_ok, completed, result = pcall(function()
                return Trapper:dismissableRunInSubprocess(function()
                    local child_ok, available, message = xpcall(function()
                        return GeminiClient.checkConnection(api_key, self.model, isKindleDevice())
                    end, debug.traceback)
                    if not child_ok then
                        logger.warn("ChapterSummariser: connection check exception:", tostring(available))
                        return { ok = false, error = tostring(available) }
                    end
                    return { ok = available == true, message = message }
                end, _("Checking Gemini access — no text generation…"))
            end)

            self.request_in_progress = false
            if not trap_ok then
                showMessage(_("Could not start the connection check. Details: ") .. tostring(completed))
                return
            end
            if not completed then
                showMessage(_("The connection check was interrupted. No chapter text was sent and no text was generated."))
                return
            end
            if type(result) == "table" and result.ok then
                showMessage(tostring(result.message or _("Gemini connection successful. No text was generated.")))
            else
                local error_message = type(result) == "table" and result.error or nil
                showMessage(tostring(error_message or _("Gemini connection check failed.")))
            end
        end)
    end)
end

return M
