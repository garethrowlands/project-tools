-- Tests for profiles.lua. Needs no test framework; run inside Hammerspoon:
--   hs -c 'return dofile("<repo>/hammerspoon/profiles-tests.lua")'
-- Returns a summary, or errors on failure.
local here = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."
local p = dofile(here .. "/profiles.lua")

local passed = 0
local function check(cond, label)
    if not cond then error("FAIL: " .. label, 2) end
    passed = passed + 1
end

local function row(key, label, extra)
    local r = {key = key, label = label, bundle = "com.example.browser", useProfiles = 1,
               dir = "Profile 1", display = label}
    for k, v in pairs(extra or {}) do r[k] = v end
    return r
end

-- entries: unusable and repeated letters are skipped, the first one wins.
local e = p.entries({row("A", "Acme"), row("", "No letter"), row("ab", "Two"),
                     row("a", "Duplicate"), row("s", "Plain", {useProfiles = 0})})
check(#e == 2, "unusable and duplicate letters skipped")
check(e[1].key == "a" and e[1].label == "Acme" and e[1].bundleID == "com.example.browser"
      and e[1].useProfiles == true and e[1].dir == "Profile 1", "fields")
check(e[2].useProfiles == false, "entry without profiles")

local withIcons = p.entries({row("i", "Icons", {icon = "P", customIcon = "C", overlay = "@profileicon"})})[1]
check(withIcons.icon == "P" and withIcons.customIcon == "C" and withIcons.overlay == "@profileicon", "icon fields")

-- menuItem
local titles = {"Pat", "Pat (Acme)", "", "Home", "Work Old", "A.b (x-y%)", "Add Profile…"}
check(p.menuItem(titles, "Acme") == 2, "bracketed name")
check(p.menuItem(titles, "Home") == 4, "exact name")
check(p.menuItem(titles, "A.b (x-y%)") == 6, "literal punctuation")
check(select(2, p.menuItem(titles, "Work")) == "none", "no partial match")
check(select(2, p.menuItem(titles, "")) == "none", "empty display matches nothing")
check(select(2, p.menuItem({"Home", "Pat (Home)"}, "Home")) == "ambiguous", "two matches")
check(p.menuItem({"Ho\u{200B}me"}, "Home") == 1, "invisible characters ignored")

-- openArgs
local function joined(entry) return table.concat(p.openArgs(entry), "|") end
check(joined(e[1]) == "-b|com.example.browser|--args|--profile-directory=Profile 1", "with profile")
check(joined(e[2]) == "-b|com.example.browser", "without profiles")
check(joined({bundleID = "x", useProfiles = true, dir = ""}) == "-b|x", "empty directory")

-- QUERY, against an in-memory copy of the columns it reads
local db = hs.sqlite3.open_memory()
assert(db:exec([[
  create table ZOPENINHANDLER (Z_PK integer, ZSCHEME text);
  create table ZOPENINHANDLERAPP (ZHANDLER integer, ZAPPORDER integer, ZCUSTOMKEY text, ZNAME text,
    ZBUNDLEIDENTIFIER text, ZBROWSERUSEPROFILES integer, ZBROWSERPROFILENAME text,
    ZBROWSERPROFILEDISPLAYNAME text, ZBROWSERPROFILEICON blob, ZCUSTOMICON blob, ZICONOVERLAY text);
  insert into ZOPENINHANDLER values (1, 'https'), (2, 'mailto');
  insert into ZOPENINHANDLERAPP values
    (1, 3, 'b', 'Second', 'x', 1, 'Default', 'Home', 'P', 'C', '@profileicon'),
    (1, 0, 'a', 'First', 'y', 0, null, null, null, null, null),
    (2, 1, 'm', 'Mail', 'z', 0, null, null, null, null, null);
]]) == hs.sqlite3.OK)
local got = {}
for r in db:nrows(p.QUERY) do got[#got + 1] = r end
db:close()
check(#got == 2 and got[1].label == "First" and got[2].label == "Second", "https apps in order")
check(got[2].key == "b" and got[2].bundle == "x" and got[2].useProfiles == 1
      and got[2].dir == "Default" and got[2].display == "Home", "column aliases")
check(got[2].icon == "P" and got[2].customIcon == "C" and got[2].overlay == "@profileicon", "icon columns")

return "profiles-tests: " .. passed .. " passed"
