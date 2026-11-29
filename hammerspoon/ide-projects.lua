-- IDE project switching: pure logic, no hs.* dependencies (see
-- ide-projects-tests.lua). Projects are read from each IDE's Window menu.
local M = {}

local INTELLIJ, VSCODE = "com.jetbrains.intellij", "com.microsoft.VSCode"

-- marker: the last fixed item of the Window menu, before the projects.
M.APPS = {
    {bundleID = INTELLIJ, name = "IntelliJ IDEA", marker = "Merge All Project Windows"},
    {bundleID = VSCODE, name = "VS Code", marker = "Arrange in Front"},
}

local markers = {}
for _, app in ipairs(M.APPS) do markers[app.bundleID] = app.marker end

local DASH = " — "

-- The project a Window menu item stands for. VS Code's items are window titles,
-- "file — project"; IntelliJ may add " [path]" to tell projects apart.
function M.projectName(bundleID, title)
    if bundleID ~= VSCODE then
        return (title:gsub(" %[[^%]]*%]$", ""))
    end
    local name = title:gsub("^● ", "")
    local from = 1
    while true do
        local _, last = name:find(DASH, from, true)
        if not last then break end
        from = last + 1
    end
    return (name:sub(from):gsub(" %(Workspace%)$", ""))
end

-- The projects among a Window menu's item titles: those between the first blank
-- after the marker and the next one. nil if the marker isn't there.
function M.menuProjects(bundleID, titles)
    local at
    for i, title in ipairs(titles) do
        if title == markers[bundleID] then at = i end
    end
    if not at then return nil end
    local i = at + 1
    while titles[i] == "" do i = i + 1 end
    -- Without a blank, what follows the marker is another menu command.
    if i == at + 1 then return {} end
    local found, seen = {}, {}
    while titles[i] and titles[i] ~= "" do
        -- IntelliJ lists its welcome screen as if it were a project.
        if titles[i] ~= "IntelliJ IDEA Home" then
            local name = M.projectName(bundleID, titles[i])
            seen[name] = (seen[name] or 0) + 1
            found[#found + 1] = {name = name, bundleID = bundleID, index = i, nth = seen[name]}
        end
        i = i + 1
    end
    return found
end

local ANY = "abcdefghijklmnopqrstuvwxyz0123456789"

local function pick(name, taken)
    local words = {}
    for word in name:lower():gmatch("[^%-_%. ]+") do
        word = word:gsub("[^a-z0-9]", "")
        if word ~= "" then words[#words + 1] = word end
    end
    local joined = table.concat(words)
    local want = #words > 1 and words[1]:sub(1, 1) .. words[2]:sub(1, 1) or joined:sub(1, 2)
    if #want == 2 and not taken[want] then return want end
    local first = joined:sub(1, 1)
    if first ~= "" then
        for c in (joined:sub(2) .. ANY):gmatch(".") do
            if not taken[first .. c] then return first .. c end
        end
    end
    for a in ANY:gmatch(".") do
        for b in ANY:gmatch(".") do
            if not taken[a .. b] then return a .. b end
        end
    end
end

-- found, sorted by name, each given a two-character code of its own.
function M.rows(found)
    local rows = {}
    for i, project in ipairs(found) do rows[i] = project end
    table.sort(rows, function(a, b)
        local x, y = a.name:lower(), b.name:lower()
        if x ~= y then return x < y end
        if a.bundleID ~= b.bundleID then return a.bundleID < b.bundleID end
        return a.index < b.index
    end)
    local taken = {}
    for _, row in ipairs(rows) do
        row.code = pick(row.name, taken)
        taken[row.code] = true
    end
    return rows
end

-- What a key does with typed already entered: ("typed", string),
-- ("choose", row), ("reject", typed) or ("close"). A key that matches nothing
-- is rejected rather than closing: codes are two keys, and the second would
-- reach the app behind.
function M.press(rows, typed, key)
    if key == "escape" then return "close" end
    if key == "delete" then return "typed", typed:sub(1, -2) end
    local entered = typed .. key
    local prefix = false
    for _, row in ipairs(rows) do
        if row.code == entered then return "choose", row end
        if row.code:sub(1, #entered) == entered then prefix = true end
    end
    if prefix then return "typed", entered end
    return "reject", typed
end

-- What to do with a key press while the list is up: "pass" it to the hotkey
-- bound to it, or eat it and "reject" it or "close" the list.
-- key: a key name as in hs.keycodes.map; bound: set of the keys with hotkeys.
function M.tapAction(key, flags, bound)
    if flags.cmd or flags.ctrl then return "close" end
    if flags.alt or flags.shift or not bound[key] then return "reject" end
    return "pass"
end

return M
