-- LDoc (https://github.com/lunarmodules/LDoc): lulibre's Lua API reference,
-- from the doc comments in lua/. `make api` writes it to build/api.
project = "lulibre"
title = "lulibre: the Lua API"
description = "Lua modules and extension points for scripts and init.lua."
full_description =
	"Function signatures, return values and waits are documented on each module page. The Manual links include native APIs, commands, settings and events."
file = {
	-- what a script requires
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
	"lua/net/services.lua",
	"lua/net/_arxiv.lua",
	"lua/net/datasets.lua",
	-- lulibre's own: the packaged grammar and commands, and the internal
	-- modules (lulib._name)
	"lua/exprman/_pages.lua",
	"lua/cmd.lua",
	"lua/lulib/_propose.lua",
	"lua/lulib/_generation.lua",
	"lua/lulib/_rank.lua",
	"lua/lulib/_sources.lua",
	"lua/lulib/_kept.lua",
	"lua/lulib/_ids.lua",
	"lua/lulib/_check.lua",
	"lua/lulib/_evidence.lua",
	"lua/lulib/_review.lua",
	"lua/lulib/_completion.lua",
	"lua/lulib/_verify.lua",
	"lua/lulib/_recheck.lua",
	"lua/lulib/_rewrites.lua",
	"lua/lulib/_capture.lua",
	"lua/lulib/_sync.lua",
	"lua/lulib/_beside.lua",
	"lua/lulib/_browse.lua",
	"lua/lulib/_dialogs.lua",
	"lua/lulib/_dupes.lua",
	"lua/lulib/_orphans.lua",
	"lua/lulib/_remove.lua",
	"lua/lulib/_columns.lua",
	"lua/lulib/_offline.lua",
	"lua/lulib/_history.lua",
	"lua/lulib/_snapshots.lua",
	"lua/lulib/_datasets.lua",
	"lua/lulib/_bib.lua",
	"lua/lulib/_names.lua",
	"lua/lulib/_junk.lua",
	"lua/lulib/_titlecase.lua",
	"lua/lulib/_notation.lua",
	"lua/lulib/_detex.lua",
	"lua/lulib/_layouts.lua",
	"lua/lulib/_titlepage.lua",
	"lua/lulib/_taxonomy.lua",
	"lua/lulib/_template.lua",
	"lua/lulib/_config.lua",
	"lua/lulib/_options.lua",
	"lua/lulib/_uiman.lua",
	"lua/lulib/_eval.lua",
	"lua/lulib/_prelude.lua",
	"lua/lulib/_expose.lua",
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
