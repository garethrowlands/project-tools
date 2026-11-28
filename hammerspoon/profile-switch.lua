-- Hammerspoon wiring for profiles.lua: a shortcut shows the browser entries
-- OpenIn lists for https links, and a letter brings that one up. A profile is
-- reached through its browser's Profiles menu, which reuses the profile's
-- window. See docs/superpowers/specs/2026-11-28-browser-profile-switcher-design.md.
local here = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."
local profiles = dofile(here .. "/profiles.lua")

local DB = os.getenv("HOME") .. "/Library/Group Containers/4QE86VV38D.app.loshadki.OpenIn"
    .. "/Library/Application Support/OpenIn/local.sqlite"

local M = {}

-- OpenIn's entries, or nil if its database can't be read or has none.
local function readEntries()
    local ok, entries = pcall(function()
        local db = assert(hs.sqlite3.open(DB, hs.sqlite3.OPEN_READONLY))
        local rows = {}
        local read, err = pcall(function()
            for r in db:nrows(profiles.QUERY) do rows[#rows + 1] = r end
        end)
        db:close()
        assert(read, err)
        return profiles.entries(rows)
    end)
    if not ok then print("[profile-switch] " .. tostring(entries)) return nil end
    if #entries == 0 then return nil end
    return entries
end

local function iconFor(entry)
    local image = entry.icon
        and hs.image.imageFromURL("data:image/tiff;base64," .. hs.base64.encode(entry.icon))
    return image or hs.image.imageFromAppBundle(entry.bundleID)
end

local function overlay(entries)
    local rowH, pad, headerH, footerH, width = 34, 14, 30, 24, 360
    local height = pad * 2 + headerH + #entries * rowH + footerH
    local focused = hs.window.focusedWindow()
    local sf = ((focused and focused:screen()) or hs.screen.mainScreen()):frame()

    local c = hs.canvas.new({x = sf.x + (sf.w - width) / 2, y = sf.y + (sf.h - height) / 2, w = width, h = height})
    c:level(hs.canvas.windowLevels.overlay)
    c:appendElements({
        type = "rectangle", action = "fill", roundedRectRadii = {xRadius = 12, yRadius = 12},
        fillColor = {white = 0.1, alpha = 0.92}, frame = {x = 0, y = 0, w = width, h = height},
    }, {
        type = "text", text = "Switch to browser", textColor = {white = 0.65}, textSize = 14,
        frame = {x = pad, y = pad, w = width - 2 * pad, h = headerH},
    })
    for i, entry in ipairs(entries) do
        local y = pad + headerH + (i - 1) * rowH
        c:appendElements({
            type = "text", text = entry.key, textColor = {red = 0.45, green = 0.7, blue = 1}, textSize = 18,
            frame = {x = pad + 4, y = y + 6, w = 20, h = rowH - 6},
        }, {
            type = "text", text = entry.label, textColor = {white = 0.95}, textSize = 16,
            textLineBreak = "truncateTail",
            frame = {x = pad + 70, y = y + 7, w = width - 2 * pad - 70, h = rowH - 7},
        })
        local icon = iconFor(entry)
        if icon then
            c:appendElements({type = "image", image = icon, frame = {x = pad + 32, y = y + 3, w = 28, h = 28}})
        end
    end
    c:appendElements({
        type = "text", text = "esc  cancel", textColor = {white = 0.5}, textSize = 12, textAlignment = "right",
        frame = {x = pad, y = height - pad - footerH + 6, w = width - 2 * pad, h = footerH},
    })
    c:show()
    return c
end

local function launch(entry)
    hs.task.new("/usr/bin/open", function(code, _, err)
        if code ~= 0 then hs.alert.show("Can't open " .. entry.label .. ": " .. err) end
    end, profiles.openArgs(entry)):start()
end

-- The items of app's Profiles menu, as accessibility elements. Walks the menu
-- bar itself: app:getMenuItems() hangs on these browsers.
local function profileMenuItems(app)
    local bar = hs.axuielement.applicationElement(app):attributeValue("AXMenuBar")
    for _, top in ipairs(bar and bar:attributeValue("AXChildren") or {}) do
        if top:attributeValue("AXTitle") == "Profiles" then
            local menu = (top:attributeValue("AXChildren") or {})[1]
            return menu and menu:attributeValue("AXChildren")
        end
    end
end

local function switchProfile(app, entry)
    local function fail(why) hs.alert.show(entry.label .. ": " .. why) end
    local items = profileMenuItems(app)
    if not items then return fail("no Profiles menu") end
    local titles = {}
    for i, item in ipairs(items) do titles[i] = item:attributeValue("AXTitle") or "" end
    local index, why = profiles.menuItem(titles, entry.display)
    if not index then
        return fail(why == "ambiguous" and "more than one matching profile in the menu"
            or "no matching profile in the menu")
    end
    if not items[index]:performAction("AXPress") then return fail("couldn't choose it in the menu") end
    app:activate()
end

-- Brings up the frontmost window of an app that has no profiles.
local function raise(app, entry)
    for _, w in ipairs(hs.window.orderedWindows()) do
        local owner = w:application()
        if owner and owner:bundleID() == entry.bundleID and w:isStandard() then return w:focus() end
    end
    for _, w in ipairs(app and app:allWindows() or {}) do
        if w:isStandard() then
            w:unminimize()
            return w:focus()
        end
    end
    launch(entry)
end

local function open(entry)
    local app = hs.application.applicationsForBundleID(entry.bundleID)[1]
    if not entry.useProfiles then raise(app, entry)
    elseif app then switchProfile(app, entry)
    else launch(entry) end
end

-- opts.mods, opts.key: the shortcut that shows, and again hides, the overlay.
function M.start(opts)
    local shown -- {canvas, modal, entries} while the overlay is up
    local api = {}

    function api.hide()
        if not shown then return end
        shown.modal:exit()
        shown.modal:delete()
        shown.canvas:delete()
        shown = nil
    end

    function api.choose(letter)
        if not shown then return end
        local entry = shown.entries[letter]
        api.hide()
        if entry then open(entry) end
    end

    function api.show()
        api.hide()
        local list = readEntries()
        if not list then
            hs.alert.show("Can't read browser entries from OpenIn")
            return
        end
        local modal, byKey = hs.hotkey.modal.new(), {}
        for _, entry in ipairs(list) do
            byKey[entry.key] = entry
            modal:bind({}, entry.key, function() api.choose(entry.key) end)
        end
        modal:bind({}, "escape", api.hide)
        shown = {canvas = overlay(list), modal = modal, entries = byKey}
        modal:enter()
    end

    api.hotkey = hs.hotkey.bind(opts.mods, opts.key, function()
        if shown then api.hide() else api.show() end
    end)
    return api
end

return M
