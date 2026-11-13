--- Controls access to a packaged module's internal functions.
-- This helper is for packaged modules; scripts should use the extension
-- points described in the Lua API guide. The `expose_modules` setting is
-- read on each lookup, including changes made with `:set`.
--
--     local own, get = require "lulib._expose" (M)
--     function own.once(book) ... end      -- internal
--     get("once")(book)                    -- M.once when exposed (yours,
--                                          -- if you redefined it), else own.once
--
-- With expose_modules on, reading M.once gives own.once unless you have
-- put a function of your own there; with it off, M has none of them and
-- the module calls its own whatever M holds.
--
-- @library lulib._expose

--- Installs conditional lookups on a module table.
-- @function expose
-- @tparam table M module table; its metatable is replaced
-- @treturn table internal functions, populated by the caller
-- @treturn function `get(name)`: the override when exposed, else the internal function
return function(M)
  local own = {}
  setmetatable(M, { __index = function(_, k) if setman.get("expose_modules") then return own[k] end end })
  local function get(name)
    if setman.get("expose_modules") then return M[name] end
    return own[name]
  end
  return own, get
end
