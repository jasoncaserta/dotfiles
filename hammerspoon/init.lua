-- Clear any stale notifications from previous Hammerspoon sessions.
for _, n in ipairs(hs.notify.deliveredNotifications()) do n:withdraw() end
hs.notify.withdrawAll()

local pendingNotifications = {}
local stickyNotifications = {}

local function hasPendingNotifications()
    for _ in pairs(pendingNotifications) do
        return true
    end
    return false
end

-- Resolve tmux binary once at load time
local tmuxBin = "/usr/bin/tmux"
for _, p in ipairs({"/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"}) do
    if hs.fs.attributes(p) then tmuxBin = p; break end
end

-- Strip characters that are unsafe in single-quoted shell arguments
local function shellSanitize(s)
    return s:gsub("[^%w@/._:-]", "")
end

-- Extract the tmux window key (e.g. "@116") from a raw window ID or session:window string
local function extractWinKey(id)
    return id:match("(@%w+)$") or id
end

-- Cached window key for the currently active tmux window in Ghostty.
-- Updated when Ghostty is activated; used by keyTap/clickTap to avoid per-keystroke shell calls.
local activeWinKey = nil

local quickTerminalKeycode = hs.keycodes.map.grave or 50

local function sendQuickTerminalToggle()
    hs.eventtap.event.newKeyEvent({"cmd"}, quickTerminalKeycode, true):post()
    hs.eventtap.event.newKeyEvent({"cmd"}, quickTerminalKeycode, false):post()
end

local function openGhosttyQuickTerminal()
    local ghostty = hs.application.get("Ghostty")
    if ghostty and ghostty:isFrontmost() then
        return
    end

    if ghostty then
        sendQuickTerminalToggle()
        return
    end

    local launched = hs.application.launchOrFocus("Ghostty")
    if not launched then
        return
    end

    local attemptsRemaining = 20
    local function waitForGhosttyAndToggle()
        local app = hs.application.get("Ghostty")
        if app and app:isFrontmost() then
            sendQuickTerminalToggle()
            return
        end
        attemptsRemaining = attemptsRemaining - 1
        if attemptsRemaining <= 0 then
            hs.application.launchOrFocus("Ghostty")
            return
        end
        hs.timer.doAfter(0.1, waitForGhosttyAndToggle)
    end

    hs.timer.doAfter(0.1, function()
        waitForGhosttyAndToggle()
    end)
end

local function updateActiveWinKey()
    -- Get all client names sorted by most-recently-active first.
    -- Skip control-mode clients: the tab spinner keeps one attached.
    local out, _ = hs.execute(tmuxBin .. " list-clients -f '#{!=:#{client_control_mode},1}' -F '#{client_activity} #{client_name}' 2>/dev/null | sort -rn")
    if not out or out:gsub("%s+", "") == "" then return end
    local clients = {}
    for line in out:gmatch("[^\n]+") do
        local client = line:match("^%d+ (.+)$")
        if client then
            client = shellSanitize(client:gsub("%s+$", ""))
            if client ~= "" then clients[#clients+1] = client end
        end
    end
    if #clients == 0 then return end
    -- When notifications are pending, scan all clients to find one showing the
    -- pending window. Clicking a Ghostty tab does not update client_activity, so
    -- the most-active client may not be the one the user just switched to.
    if hasPendingNotifications() then
        for _, client in ipairs(clients) do
            local winId, _ = hs.execute(tmuxBin .. " display-message -c '" .. client .. "' -p '#{window_id}' 2>/dev/null")
            winId = winId:gsub("%s+$", "")
            local wk = extractWinKey(winId)
            if wk ~= "" and pendingNotifications[wk] then
                activeWinKey = wk
                return
            end
        end
    end
    -- Fall back to most-active client's current window.
    local winId, _ = hs.execute(tmuxBin .. " display-message -c '" .. clients[1] .. "' -p '#{window_id}' 2>/dev/null")
    winId = winId:gsub("%s+$", "")
    if winId ~= "" then
        activeWinKey = extractWinKey(winId)
    end
end

local function dismissActiveIfPending()
    if activeWinKey and pendingNotifications[activeWinKey] and not stickyNotifications[activeWinKey] then
        dismissNotify(activeWinKey)
        hs.execute(tmuxBin .. " set-option -wuq -t '" .. activeWinKey .. "' @needs_attention 2>/dev/null; " .. tmuxBin .. " refresh-client -S 2>/dev/null")
    end
    if pendingNotifications["__bare__"] and not stickyNotifications["__bare__"] then
        dismissNotify("__bare__")
    end
end

-- Dismiss a pending notification by window key (e.g. "@116")
function dismissNotify(winKey, force)
    if stickyNotifications[winKey] and not force then
        return
    end
    local n = pendingNotifications[winKey]
    if n then
        n:withdraw()
        pendingNotifications[winKey] = nil
        stickyNotifications[winKey] = nil
    end
end

-- Dismiss any pending notifications whose window is currently visible to
-- some tmux client. Useful when invoked from tmux hooks where the hook's
-- window_id may not match the pending key (e.g. Ghostty tab switches don't
-- update tmux client_activity).
function dismissVisiblePending()
    if not hasPendingNotifications() then return end
    local out, _ = hs.execute(tmuxBin .. " list-clients -f '#{!=:#{client_control_mode},1}' -F '#{client_name}' 2>/dev/null")
    if not out then return end
    for client in out:gmatch("[^\n]+") do
        client = shellSanitize(client:gsub("%s+$", ""))
        if client ~= "" then
            local winId, _ = hs.execute(tmuxBin .. " display-message -c '" .. client .. "' -p '#{window_id}' 2>/dev/null")
            winId = winId:gsub("%s+$", "")
            local wk = extractWinKey(winId)
            if wk ~= "" and pendingNotifications[wk] and not stickyNotifications[wk] then
                dismissNotify(wk)
                hs.execute(tmuxBin .. " set-option -wuq -t '" .. wk .. "' @needs_attention 2>/dev/null; " .. tmuxBin .. " refresh-client -S 2>/dev/null")
            end
        end
    end
end

-- Dismiss all pending notifications (e.g. on tmux detach)
function dismissAllNotify()
    for k, n in pairs(pendingNotifications) do
        n:withdraw()
        pendingNotifications[k] = nil
        stickyNotifications[k] = nil
    end
end

-- A key or click in Ghostty means you've seen the tab you're on. Clear its
-- alert, even an agent's, and its finished or failed mark the way switching
-- to it does (tmux-attention.sh focus). An agent that finishes while the
-- drawer sits open on its tab alerts, since an open drawer isn't watching.
local attentionScript = (hs.execute("cat ~/.config/dotfiles/path 2>/dev/null"):gsub("%s+$", "")) .. "/scripts/tmux-attention.sh"
local function dismissWatched()
    if not hasPendingNotifications() then return end
    -- Ask tmux, not macOS, whether Ghostty has the keyboard: the quick terminal
    -- takes keys without becoming the frontmost app. A tmux client is focused
    -- only while its Ghostty window has the keyboard.
    local out, _ = hs.execute(tmuxBin .. " list-clients -f '#{&&:#{!=:#{client_control_mode},1},#{m:*focused*,#{client_flags}}}' -F '#{window_id}' 2>/dev/null")
    for wk in (out or ""):gmatch("@%d+") do
        if pendingNotifications[wk] then
            hs.execute("PATH=" .. tmuxBin:match("(.*)/") .. ":$PATH '" .. attentionScript .. "' focus '" .. wk .. "'")
            dismissNotify(wk, true)
        end
    end
end

-- Key watcher: on first keystroke in Ghostty, dismiss any visible pending notification.
-- These watchers are globals, as muteTap is: Lua collects unreferenced locals and they stop.
-- The checks run tmux on Hammerspoon's main thread, and an alert can stay
-- pending while you type elsewhere, so check at most once a second: the first
-- key at once, later ones in a single check when the second is up.
local keyCheck = { timer = nil, again = false }
local function checkAfterKey()
    if keyCheck.timer then keyCheck.again = true return end
    -- Defer so the hs.execute calls in dismissVisiblePending run outside the
    -- synchronous eventtap callback context, where they are reliable.
    keyCheck.timer = hs.timer.doAfter(0.05, function()
        dismissVisiblePending()
        dismissWatched()
        keyCheck.timer = hs.timer.doAfter(1, function()
            keyCheck.timer = nil
            if keyCheck.again then
                keyCheck.again = false
                checkAfterKey()
            end
        end)
    end)
end
keyTap = hs.eventtap.new({hs.eventtap.event.types.keyDown}, function(_event)
    if not hasPendingNotifications() then return false end
    checkAfterKey()
    return false
end)

-- Mouse click watcher: catches status-bar tab clicks that switch the tmux window.
-- Re-queries the active window and dismisses its notification if pending.
clickTap = hs.eventtap.new({hs.eventtap.event.types.leftMouseUp}, function(_event)
    if not hasPendingNotifications() then return false end
    updateActiveWinKey()
    dismissActiveIfPending()
    hs.timer.doAfter(0.05, dismissWatched)
    return false
end)

-- App watcher: dismiss active window's notification when Ghostty gains focus.
ghosttyWatcher = hs.application.watcher.new(function(name, event, _app)
    if name ~= "Ghostty" then return end
    if event == hs.application.watcher.activated then
        dismissVisiblePending()
    end
end)
ghosttyWatcher:start()

-- Start eventtaps unconditionally — handlers early-return when nothing is
-- pending, so the cost is negligible and we avoid state bugs where reloads
-- happen while Ghostty is not frontmost.
keyTap:start()
clickTap:start()

-- Notification helper invoked via the hammerspoon://showNotify URL event.
function showNotify(title, message, windowId, sticky, silent)
    local winKey = "__bare__"
    if windowId and windowId ~= "" then
        winKey = extractWinKey(windowId)
    end
    if silent == "1" then
        -- Quiet mode: no banner or sound, but keep the tab pending so a key or
        -- click in it clears its mark (dismissWatched).
        if pendingNotifications[winKey] then pendingNotifications[winKey]:withdraw() end
        pendingNotifications[winKey] = { withdraw = function() end }
        stickyNotifications[winKey] = true
        return
    end
    -- Track which window has an active notification so keyTap can dismiss
    -- it without querying tmux first (handles the case where activeWinKey
    -- was not set yet, e.g. on first load before Ghostty was activated).
    if winKey ~= "__bare__" then activeWinKey = winKey end
    local n = hs.notify.new(function()
        pendingNotifications[winKey] = nil
        stickyNotifications[winKey] = nil
        openGhosttyQuickTerminal()
        if windowId and windowId ~= "" then
            local safeWindowId = shellSanitize(windowId)
            local safeWinKey = shellSanitize(winKey)
            local client, _ = hs.execute(tmuxBin .. " list-clients -f '#{!=:#{client_control_mode},1}' -F '#{client_activity} #{client_name}' | sort -rn | head -1 | awk '{print $2}'")
            client = shellSanitize(client:gsub("%s+$", ""))
            if client ~= "" then
                hs.execute(tmuxBin .. " switch-client -c '" .. client .. "' -t '" .. safeWindowId .. "' 2>/dev/null")
            end
            if safeWinKey ~= "" then
                hs.execute(tmuxBin .. " set-option -wuq -t '" .. safeWinKey .. "' @needs_attention 2>/dev/null; " .. tmuxBin .. " refresh-client -S 2>/dev/null")
            end
        end
    end, {
        title = title,
        informativeText = message,
        soundName = "Glass",
        hasActionButton = false,
        withdrawAfter = 0,
    })
    if pendingNotifications[winKey] then
        pendingNotifications[winKey]:withdraw()
    end
    pendingNotifications[winKey] = n
    stickyNotifications[winKey] = sticky == true or sticky == "1"
    n:send()
end

-- URL event handlers. Shell scripts invoke these via `open -g hammerspoon://<action>?...`.
-- Using hs.urlEvent instead of hs.ipc because hs.ipc's CFMessagePort IPC crashes
-- Hammerspoon 1.1.1 on macOS 26 with a PAC signature trap.
local function b64decode(s)
    if not s or s == "" then return "" end
    return hs.base64.decode(s) or ""
end

local urlEvent = require("hs.urlEvent")
require("hs.base64")

urlEvent.bind("shownotify", function(_, params)
    local title = b64decode(params.title)
    local message = b64decode(params.message)
    local target = b64decode(params.target)
    showNotify(title, message, target, params.sticky, params.silent)
end)

urlEvent.bind("dismissnotify", function(_, params)
    if params.winKey and params.winKey ~= "" then
        dismissNotify(params.winKey, params.force == "1")
    end
end)

urlEvent.bind("dismissvisiblepending", function()
    dismissVisiblePending()
end)

urlEvent.bind("dismissallnotify", function()
    dismissAllNotify()
end)

-- TH80 knob click sends Mute: use it to toggle output between headphones
-- (BIGFOOT) and speakers (KinMax). Catches Mute from every keyboard.
local audioToggle = { "BIGFOOT", "KinMax USB Audio-B2" }
-- Global, not local: Lua garbage-collects an unreferenced local and the tap stops.
muteTap = hs.eventtap.new({hs.eventtap.event.types.systemDefined}, function(event)
    local key = event:systemKey()
    if key.key ~= "MUTE" then return false end
    -- Only with both outputs present: elsewhere (a follower Mac, a laptop away
    -- from the desk, the KVM switched away) Mute keeps its normal job.
    local devices = {}
    for i, name in ipairs(audioToggle) do
        devices[i] = hs.audiodevice.findOutputByName(name)
        if not devices[i] then return false end
    end
    if key.down and not key["repeat"] then
        local current = hs.audiodevice.defaultOutputDevice()
        local dev = (current and current:name() == audioToggle[1]) and devices[2] or devices[1]
        if dev:setDefaultOutputDevice() then
            dev:setDefaultEffectDevice()
        else
            hs.alert.show("Couldn't switch to " .. dev:name(), 1.5)
        end
    end
    return true
end)
muteTap:start()

-- install.sh can't read macOS's privacy database, so report Accessibility here.
do
    local dir = os.getenv("HOME") .. "/.local/state/dotfiles"
    hs.fs.mkdir(os.getenv("HOME") .. "/.local/state")
    hs.fs.mkdir(dir)
    local f = io.open(dir .. "/hammerspoon-accessibility", "w")
    if f then f:write(tostring(hs.accessibilityState())); f:close() end
end
