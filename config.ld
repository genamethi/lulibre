-- LDoc (https://github.com/lunarmodules/LDoc): lulibre's Lua API reference,
-- from the doc comments in lua/. `make api` writes it to build/api.
project = "lulibre"
title = "lulibre: the Lua API"
description = "Lua modules and extension points for scripts and init.lua."
full_description =
	"Function signatures, return values and waits are documented on each module page. The Lua API guide covers native APIs, commands, settings and events."
file = {
	-- Public Lua modules. Native modules and the uiman globals are in docs/api.md.
	"lua/expr.lua",
	"lua/lex.lua",
	"lua/exprman.lua",
	"lua/iter.lua",
	"lua/sql.lua",
	"lua/wit.lua",
	"lua/trust.lua",
	"lua/units.lua",
	"lua/net/init.lua",
	"lua/net/service.lua",
	"lua/cmd.lua",
}
dir = "build/api"
format = "markdown"
-- -D site makes links local when the reference is embedded in the manual.
-- Standalone builds link to the published manual at every page depth.
local embedded = site
site = nil -- consume the custom flag before LDoc validates config keys
postprocess_html = function(html, module)
	local root = "https://lulibre.readthedocs.io/en/latest/"
	if embedded then root = module and "../../" or "../" end
	return (html:gsub("LULIBRE_MANUAL_ROOT/", root))
end
sort = false
no_space_before_args = true

-- Each module's opening comment names it with @library (a part of
-- one, @submodule). The modules written in C (bookman, store, txt, mesr,
-- curl, setman, ...) are in docs/api.md.
new_type("library", "Library", true)
template = "tools/ldoc"
