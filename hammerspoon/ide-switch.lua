-- Hammerspoon wiring for ide-projects.lua: a shortcut lists the projects open
-- in the IDEs, and a two-character code or a click brings one up through its
-- IDE's Window menu. See
-- docs/superpowers/specs/2026-11-29-ide-project-switcher-design.md.
require("hs.axuielement")
local here = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."
local projects = dofile(here .. "/ide-projects.lua")
local profiles = dofile(here .. "/profiles.lua") -- for inside and rowAt

local M = {}

-- The items of app's Window menu, as accessibility elements. Walks the menu bar
-- itself: app:getMenuItems() can hang.
local function windowMenuItems(app)
    local bar = hs.axuielement.applicationElement(app):attributeValue("AXMenuBar")
    for _, top in ipairs(bar and bar:attributeValue("AXChildren") or {}) do
        if top:attributeValue("AXTitle") == "Window" then
            local menu = (top:attributeValue("AXChildren") or {})[1]
            return menu and menu:attributeValue("AXChildren")
        end
    end
end

-- The projects in app's Window menu and the menu's items, or nil if the menu
-- can't be read.
local function read(app, bundleID)
    local items = windowMenuItems(app)
    if not items then return nil end
    local titles = {}
    for i, item in ipairs(items) do titles[i] = item:attributeValue("AXTitle") or "" end
    local found = projects.menuProjects(bundleID, titles)
    if found then return found, items end
end

-- Every open project of every running IDE, and the names of IDEs that couldn't
-- be read.
local function openProjects()
    local all, unread = {}, {}
    for _, ide in ipairs(projects.APPS) do
        for _, app in ipairs(hs.application.applicationsForBundleID(ide.bundleID)) do
            local found = read(app, ide.bundleID)
            if not found then unread[#unread + 1] = ide.name end
            for _, project in ipairs(found or {}) do
                project.app = app
                all[#all + 1] = project
            end
        end
    end
    return all, unread
end

-- The menu item for row as the menu is now, or nil.
local function currentItem(row)
    local found, items = read(row.app, row.bundleID)
    for _, project in ipairs(found or {}) do
        if project.name == row.name and project.nth == row.nth then return items[project.index] end
    end
end

local rowH, pad, headerH, footerH, width = 34, 14, 30, 24, 400
local blue, white = {red = 0.45, green = 0.7, blue = 1}, {white = 0.95}
local typedColour, dim = {red = 1, green = 0.8, blue = 0.3}, {white = 0.35}

local function overlay(rows)
    local height = pad * 2 + headerH + #rows * rowH + footerH
    local focused = hs.window.focusedWindow()
    local sf = ((focused and focused:screen()) or hs.screen.mainScreen()):frame()

    local c = hs.canvas.new({x = sf.x + (sf.w - width) / 2, y = sf.y + (sf.h - height) / 2, w = width, h = height})
    c:level(hs.canvas.windowLevels.overlay)
    c:appendElements({
        type = "rectangle", action = "fill", roundedRectRadii = {xRadius = 12, yRadius = 12},
        fillColor = {white = 0.1, alpha = 0.92}, frame = {x = 0, y = 0, w = width, h = height},
    }, {
        type = "text", text = "Switch to project", textColor = {white = 0.65}, textSize = 14,
        frame = {x = pad, y = pad, w = width - 2 * pad, h = headerH},
    })
    local parts = {} -- row -> element indexes
    for i, row in ipairs(rows) do
        local y = pad + headerH + (i - 1) * rowH
        local part = {}
        local function add(element)
            c:appendElements(element)
            return c:elementCount()
        end
        part.highlight = add({
            type = "rectangle", action = "skip", roundedRectRadii = {xRadius = 6, yRadius = 6},
            fillColor = {red = 0.2, green = 0.5, blue = 1, alpha = 0.45},
            frame = {x = pad / 2, y = y, w = width - pad, h = rowH},
        })
        for n = 1, 2 do
            part[n] = add({
                type = "text", text = row.code:sub(n, n), textColor = blue, textSize = 18, textFont = "Menlo",
                frame = {x = pad + 4 + (n - 1) * 11, y = y + 6, w = 14, h = rowH - 6},
            })
        end
        local icon = hs.image.imageFromAppBundle(row.bundleID)
        if icon then
            part.icon = add({type = "image", image = icon, frame = {x = pad + 36, y = y + 3, w = 28, h = 28}})
        end
        part.name = add({
            type = "text", text = row.name, textColor = white, textSize = 16,
            textLineBreak = "truncateTail",
            frame = {x = pad + 74, y = y + 7, w = width - 2 * pad - 74, h = rowH - 7},
        })
        parts[i] = part
    end
    c:appendElements({
        type = "text", text = "esc  cancel", textColor = {white = 0.5}, textSize = 12, textAlignment = "right",
        frame = {x = pad, y = height - pad - footerH + 6, w = width - 2 * pad, h = footerH},
    })
    -- Invisible, over everything in the row, to report the pointer arriving and leaving.
    for i = 1, #rows do
        c:appendElements({
            type = "rectangle", action = "fill", fillColor = {alpha = 0}, id = i, trackMouseEnterExit = true,
            frame = {x = 0, y = pad + headerH + (i - 1) * rowH, w = width, h = rowH},
        })
    end
    c:mouseCallback(function(canvas, message, i)
        if parts[i] then
            canvas[parts[i].highlight].action = message == "mouseEnter" and "fill" or "skip"
        end
    end)
    c:show()

    -- A brief red edge: the key was not taken.
    local flashing
    local function flash()
        if flashing then flashing:stop() end
        c[1].action, c[1].strokeColor, c[1].strokeWidth = "strokeAndFill", {red = 1, green = 0.35, blue = 0.3}, 4
        flashing = hs.timer.doAfter(0.2, function()
            -- The canvas may have been deleted meanwhile.
            pcall(function() c[1].action = "fill" end)
        end)
    end

    -- Dims the rows that no longer match, and marks what has been typed in the rest.
    local function showTyped(typed)
        for i, row in ipairs(rows) do
            local part, matches = parts[i], row.code:sub(1, #typed) == typed
            for n = 1, 2 do
                c[part[n]].textColor = not matches and dim or n <= #typed and typedColour or blue
            end
            c[part.name].textColor = matches and white or dim
            if part.icon then c[part.icon].imageAlpha = matches and 1 or 0.3 end
        end
    end
    return c, showTyped, flash
end

-- opts.mods, opts.key: the shortcut that shows, and again hides, the overlay.
function M.start(opts)
    local shown -- {canvas, showTyped, flash, modal, tap, rows, typed} while the overlay is up
    local api = {}

    function api.hide()
        if not shown then return end
        shown.tap:stop()
        shown.modal:exit()
        shown.modal:delete()
        shown.canvas:delete()
        shown = nil
    end

    local function choose(row)
        local function fail(why) hs.alert.show(row.name .. ": " .. why) end
        if not row.app:isRunning() then return fail("no longer open") end
        local item = currentItem(row)
        if not item then return fail("no longer open") end
        if not item:performAction("AXPress") then return fail("couldn't choose it in the menu") end
        row.app:activate()
        -- IntelliJ's menu can still list a closed project until it is in front.
        api.checking = hs.timer.doAfter(1, function()
            if row.app:isRunning() and not currentItem(row) then fail("no longer open") end
        end)
    end

    function api.press(key)
        if not shown then return end
        local action, value = projects.press(shown.rows, shown.typed, key)
        if action == "typed" then
            shown.typed = value
            shown.showTyped(value)
            return
        end
        if action == "reject" then return shown.flash() end
        api.hide()
        if action == "choose" then choose(value) end
    end

    function api.isShown() return shown ~= nil end

    function api.show()
        api.hide()
        local found, unread = openProjects()
        for _, name in ipairs(unread) do hs.alert.show(name .. ": can't read the Window menu") end
        if #found == 0 then
            if #unread == 0 then hs.alert.show("No IDE projects open") end
            return
        end
        local rows = projects.rows(found)
        -- Every code character is bound, matching or not, so that a stray one is
        -- caught even under secure input (password fields), which hides keys
        -- from event taps but not from hotkeys.
        local modal, bound = hs.hotkey.modal.new(), {}
        local keys = {"escape", "delete"}
        for c in ("abcdefghijklmnopqrstuvwxyz0123456789"):gmatch(".") do keys[#keys + 1] = c end
        for _, key in ipairs(keys) do
            bound[key] = true
            modal:bind({}, key, function() api.press(key) end)
        end
        local canvas, showTyped, flash = overlay(rows)
        local events = hs.eventtap.event
        local types = events.types
        local watched = {types.keyDown, types.leftMouseDown, types.rightMouseDown, types.otherMouseDown}
        local tap = hs.eventtap.new(watched, function(event)
            -- A click elsewhere closes and still lands. One on the overlay is
            -- eaten, and a left click on a row chooses it.
            if event:getType() ~= types.keyDown then
                local frame, point = canvas:frame(), event:location()
                if not profiles.inside(frame, point) then
                    api.hide()
                    return false
                end
                local i = event:getType() == types.leftMouseDown
                    and profiles.rowAt(frame, point, pad + headerH, rowH, #rows)
                -- Not from inside the callback: switching is too slow for a tap.
                if i then
                    api.chosen = hs.timer.doAfter(0, function()
                        if not shown then return end
                        api.hide()
                        choose(rows[i])
                    end)
                end
                return true
            end
            -- Held keys, the shortcut itself included, must not close it.
            if event:getProperty(events.properties.keyboardEventAutorepeat) ~= 0 then return true end
            local action = projects.tapAction(hs.keycodes.map[event:getKeyCode()], event:getFlags(), bound)
            if action == "pass" then return false end
            if action == "close" then api.hide() else shown.flash() end
            return true
        end)
        shown = {canvas = canvas, showTyped = showTyped, flash = flash, modal = modal, tap = tap, rows = rows, typed = ""}
        modal:enter()
        tap:start()
    end

    api.hotkey = hs.hotkey.bind(opts.mods, opts.key, function()
        if shown then api.hide() else api.show() end
    end)
    return api
end

return M
