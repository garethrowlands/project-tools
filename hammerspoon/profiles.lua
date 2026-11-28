-- Browser profile switching: pure logic, no hs.* dependencies (see
-- profiles-tests.lua). The entries are the apps OpenIn lists for https links.
local M = {}

-- Against OpenIn's local.sqlite, which is private to OpenIn and may change.
M.QUERY = [[
  select a.ZCUSTOMKEY as key, a.ZNAME as label, a.ZBUNDLEIDENTIFIER as bundle,
         a.ZBROWSERUSEPROFILES as useProfiles, a.ZBROWSERPROFILENAME as dir,
         a.ZBROWSERPROFILEDISPLAYNAME as display, a.ZBROWSERPROFILEICON as icon,
         a.ZCUSTOMICON as customIcon, a.ZICONOVERLAY as overlay
  from ZOPENINHANDLERAPP a join ZOPENINHANDLER h on h.Z_PK = a.ZHANDLER
  where h.ZSCHEME = 'https'
  order by a.ZAPPORDER
]]

-- rows: tables keyed by QUERY's column names. A row without a usable letter, or
-- with one already taken, is left out.
function M.entries(rows)
    local out, taken = {}, {}
    for _, r in ipairs(rows) do
        local key = (r.key or ""):lower()
        if key:match("^[a-z0-9]$") and not taken[key] and r.bundle then
            taken[key] = true
            out[#out + 1] = {
                key = key, label = r.label or r.bundle, bundleID = r.bundle,
                useProfiles = r.useProfiles == 1, dir = r.dir or "",
                display = r.display or "", icon = r.icon,
                customIcon = r.customIcon, overlay = r.overlay,
            }
        end
    end
    return out
end

-- Zero-width characters and direction marks, which browsers put in names.
local invisible = {"\u{200B}", "\u{200C}", "\u{200D}", "\u{200E}", "\u{200F}", "\u{2060}", "\u{FEFF}"}

local function clean(name)
    for _, ch in ipairs(invisible) do name = name:gsub(ch, "") end
    return name
end

-- The Profiles menu item for a display name: Edge names the item after it,
-- Chrome as "<account> (<display>)". Returns its index in titles, or nil and
-- "none" or "ambiguous".
function M.menuItem(titles, display)
    local want = clean(display)
    if want == "" then return nil, "none" end
    local suffix = " (" .. want .. ")"
    local found
    for i, title in ipairs(titles) do
        local t = clean(title)
        if t == want or t:sub(-#suffix) == suffix then
            if found then return nil, "ambiguous" end
            found = i
        end
    end
    if not found then return nil, "none" end
    return found
end

-- Arguments for /usr/bin/open, to start a browser that has nothing to bring up.
-- Never -n: that opens a new window even when the profile already has one.
function M.openArgs(entry)
    local args = {"-b", entry.bundleID}
    if entry.useProfiles and (entry.dir or "") ~= "" then
        args[#args + 1] = "--args"
        args[#args + 1] = "--profile-directory=" .. entry.dir
    end
    return args
end

return M
