--- @since 26.1.22
-- Preview a PlantUML file as the rendered diagram: `plantuml` to SVG, then
-- `resvg` to a PNG sized for the preview pane, so it stays sharp. A diagram is
-- shown whole, except a very tall one, which fills the pane's width and scrolls
-- (J/K, or the mouse wheel over the preview). The full render is cached, so
-- scrolling only crops it. Needs `plantuml`, `resvg` and `magick`.

-- RENDER's arguments: FILE OUT PANE_WIDTH PANE_HEIGHT.
-- "Very tall": more than twice as high as wide, and taller than the pane's
-- shape. The background is the one the diagram declares (PlantUML puts it in
-- the SVG's style, which resvg ignores), else mid-grey, so both black and white
-- text stay visible.
local RENDER = [==[
svg=$(plantuml -tsvg -pipe < "$1") || exit
root=$(printf %s "$svg" | head -c 1000)
bg=$(printf %s "$root" | grep -o 'background:#[0-9A-Fa-f]*' | head -n 1)
bg=${bg#background:}
sw=$(printf %s "$root" | sed -n 's/.* width="\([0-9]*\)px".*/\1/p' | head -n 1)
sh=$(printf %s "$root" | sed -n 's/.* height="\([0-9]*\)px".*/\1/p' | head -n 1)
if [ "${sh:-0}" -gt $((2 * ${sw:-1})) ] && [ $((sh * $3)) -gt $(($4 * sw)) ]; then
	printf %s "$svg" | resvg --background "${bg:-#808080}" -w "$3" --resources-dir . - "$2.part"
else
	printf %s "$svg" | resvg --background "${bg:-#808080}" -w "$3" -h "$4" --resources-dir . - "$2.part"
fi && mv "$2.part" "$2"
]==]

local function fail(job, err)
	ya.preview_widget(job, ui.Text(tostring(err)):area(job.area):wrap(ui.Wrap.YES))
end

-- The preview pane's size in pixels, capped by [preview] max_width/height.
local function canvas(area)
	local cw, ch = rt.term.cell_size()
	if not cw then
		return rt.preview.max_width, rt.preview.max_height
	end

	return math.min(rt.preview.max_width, math.floor(area.w * cw)),
		math.min(rt.preview.max_height, math.floor(area.h * ch))
end

local function run(cmd, args)
	local output, err = Command(cmd):arg(args):stderr(Command.PIPED):output()
	if not output then
		return string.format("Failed to run `%s`: %s", cmd, err)
	elseif not output.status.success then
		-- Drop the line Java prints whenever JAVA_TOOL_OPTIONS is set.
		return string.format("`%s` failed: %s", cmd, (output.stderr:gsub("Picked up JAVA_TOOL_OPTIONS:[^\n]*\n", "")))
	end
end

local function peek(_, job)
	local base = ya.file_cache { file = job.file, skip = 0 }
	if not base then
		return
	end

	local w, h = canvas(job.area)
	local full = string.format("%s-puml-%dx%d.png", tostring(base), w, h)
	if not fs.cha(Url(full)) then
		local err = run("sh", { "-c", RENDER, "sh", tostring(job.file.path), full, tostring(w), tostring(h) })
		if err then
			return fail(job, err)
		end
	end

	local info, err = ya.image_info(Url(full))
	if not info then
		return fail(job, "Failed to read the rendered diagram: " .. tostring(err))
	end

	local shown = full
	if info.h > h then
		-- One unit of scroll is a tenth of the pane; J and K move five.
		local step = math.max(1, math.floor(h / 10))
		local last = math.ceil((info.h - h) / step)
		if job.skip > last then
			return ya.emit("peek", { last, only_if = job.file.url, upper_bound = true })
		end

		local top = math.min(job.skip * step, info.h - h)
		shown = string.format("%s-puml-view.png", tostring(base))
		local crop = string.format("%dx%d+0+%d", info.w, h, top)
		local crop_err = run("magick", { full, "-crop", crop, "+repage", "-define", "png:compression-level=1", shown })
		if crop_err then
			return fail(job, crop_err)
		end
	end

	ya.image_show(Url(shown), job.area)
	ya.preview_widget(job)
end

local function seek(_, job)
	local hovered = cx.active.current.hovered
	if hovered and hovered.url == job.file.url then
		local skip = math.max(0, cx.active.preview.skip + job.units)
		ya.emit("peek", { skip, only_if = job.file.url })
	end
end

return { peek = peek, seek = seek }
