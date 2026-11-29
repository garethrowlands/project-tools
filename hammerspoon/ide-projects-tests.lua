-- Tests for ide-projects.lua. Needs no test framework; run inside Hammerspoon:
--   hs -c 'return dofile("<repo>/hammerspoon/ide-projects-tests.lua")'
-- Returns a summary, or errors on failure.
local here = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."
local p = dofile(here .. "/ide-projects.lua")

local passed = 0
local function check(cond, label)
    if not cond then error("FAIL: " .. label, 2) end
    passed = passed + 1
end

local IJ, VS = "com.jetbrains.intellij", "com.microsoft.VSCode"

check(p.projectName(VS, "main.lua — project-tools") == "project-tools", "file and project")
check(p.projectName(VS, "project-tools") == "project-tools", "no file")
check(p.projectName(VS, "● a — b.md — notes") == "notes", "unsaved, dash in file")
check(p.projectName(VS, "● Untitled-1") == "Untitled-1", "unsaved, no folder")
check(p.projectName(VS, "x.ts — shop (Workspace)") == "shop", "workspace")
check(p.projectName(IJ, "catalog-data") == "catalog-data", "plain")
check(p.projectName(IJ, "catalog-data [~/a/catalog-data]") == "catalog-data", "path suffix")

local ij = p.menuProjects(IJ, {"Minimize", "", "Merge All Project Windows", "", "demo", "demo"})
check(#ij == 2 and ij[1].name == "demo" and ij[1].bundleID == IJ and ij[1].index == 5
      and ij[1].nth == 1 and ij[2].index == 6 and ij[2].nth == 2, "intellij, same name twice")
local vs = p.menuProjects(VS, {"Arrange in Front", "", "a.lua — one", "", "Other"})
check(#vs == 1 and vs[1].name == "one", "stops at the next blank")
check(#p.menuProjects(VS, {"Bring All to Front", "Arrange in Front"}) == 0, "none open")
check(p.menuProjects(VS, {"Minimize", "", "one"}) == nil, "no marker")
check(#p.menuProjects(IJ, {"Merge All Project Windows", "", "IntelliJ IDEA Home"}) == 0, "welcome screen")

local function codes(...)
    local found = {}
    for i, name in ipairs({...}) do found[i] = {name = name, bundleID = IJ, index = i} end
    local out = {}
    for i, r in ipairs(p.rows(found)) do out[i] = r.name .. "=" .. r.code end
    return table.concat(out, " ")
end
check(codes("project-tools", "catalog-search", "catalog-data")
      == "catalog-data=cd catalog-search=cs project-tools=pt", "initials, sorted")
check(codes("notes") == "notes=no", "one word")
check(codes("Big_red.box") == "Big_red.box=br", "separators, case, three words")
check(codes("catalog-search", "cart-service") == "cart-service=cs catalog-search=ca", "clash")
check(codes("catalog-data", "catalog-data") == "catalog-data=cd catalog-data=ca", "same name")

local many = {}
for i = 1, 40 do many[i] = {name = "c-" .. i, bundleID = IJ, index = i} end
local seen = {}
for _, r in ipairs(p.rows(many)) do
    check(r.code:match("^[a-z0-9][a-z0-9]$") and not seen[r.code], "unique code " .. r.code)
    seen[r.code] = true
end
for _, name in ipairs({"x", "é", "---"}) do
    check(p.rows({{name = name, bundleID = IJ, index = 1}})[1].code:match("^[a-z0-9][a-z0-9]$"),
          "two characters for " .. name)
end

local list = {{code = "cd"}, {code = "cs"}}
local a, v = p.press(list, "", "c"); check(a == "typed" and v == "c", "first key")
a, v = p.press(list, "c", "s"); check(a == "choose" and v == list[2], "second key")
a, v = p.press(list, "c", "delete"); check(a == "typed" and v == "", "backspace")
a, v = p.press(list, "", "delete"); check(a == "typed" and v == "", "backspace when empty")
-- A mistyped key must not close the list: the next key would reach the app.
a, v = p.press(list, "", "z"); check(a == "reject" and v == "", "no match stays open")
a, v = p.press(list, "c", "z"); check(a == "reject" and v == "c", "no match keeps what was typed")
check(p.press(list, "c", "escape") == "close", "escape")

-- tapAction: what the event tap does with a key press.
local bound = {a = true, escape = true, delete = true}
check(p.tapAction("a", {}, bound) == "pass", "bound key goes to its hotkey")
check(p.tapAction("escape", {}, bound) == "pass" and p.tapAction("delete", {}, bound) == "pass", "escape, delete")
check(p.tapAction("space", {}, bound) == "reject" and p.tapAction("return", {}, bound) == "reject", "other keys")
check(p.tapAction("a", {shift = true}, bound) == "reject" and p.tapAction("a", {alt = true}, bound) == "reject",
      "shift, alt")
check(p.tapAction("a", {cmd = true}, bound) == "close" and p.tapAction("tab", {ctrl = true}, bound) == "close",
      "cmd and ctrl shortcuts close")

return "ide-projects-tests: " .. passed .. " passed"
