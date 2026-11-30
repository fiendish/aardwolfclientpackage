-- Make it possible to replace or wrap the behavior of a global function even before that
-- function is defined. This allows our lua code to wrap MUSHclient callbacks even if the
-- plugin defines them after our code runs. We use this for e.g. altering the behavior of
-- the OnPluginDisable and OnPluginClose callbacks in themed windows, and for wrapping
-- the movement callbacks in Bast's plugins that don't use the default movement handler.
--
-- Defining a global function in Lua assigns a function to _G[name]. We keep that key
-- absent which makes function lookups go through _G's metatable, allowing us to capture
-- assignments, store the original function separately, and return the desired function
-- wrapped by our own behavior.
local callbacks = {}
local by_target = setmetatable({[_G] = callbacks}, {__mode = "k"})
local world_methods = rawget(_G, "world")

-- Combine wrappers. The last one added runs first.
local function rebuild(entry)
   local call = entry.original
   for _, layer in ipairs(entry.wrappers) do
      local original = call
      call = function(...) return layer(original, ...) end
   end
   entry.call = call
end

local function new_entry(original, wrappers)
   local entry = {original = original, call = original, wrappers = wrappers or {}}
   entry.dispatch = function(...) return entry.call(...) end
   return entry
end

-- Preserve existing behavior for other globals.
local previous = getmetatable(_G) or {}
local mt = {}
for key, value in pairs(previous) do mt[key] = value end

mt.__index = function(t, key)
   local entry = callbacks[key]
   if entry then
      if entry.native and entry.original == entry.native and not entry.global_only then
         return entry.native
      end
      return entry.dispatch
   end
   if type(previous.__index) == "function" then return previous.__index(t, key) end
   if previous.__index then return previous.__index[key] end
end

-- Keep wrappers when the plugin defines or replaces the function.
mt.__newindex = function(t, key, value)
   local entry = callbacks[key]
   if entry then
      if entry.native then
         -- A plugin can save the current function and call it from its replacement.
         if value == entry.dispatch then return end
         local replacement = new_entry(value == nil and entry.native or value, entry.wrappers)
         replacement.native, replacement.global_only = entry.native, entry.global_only
         callbacks[key] = replacement
         entry = replacement
      else
         entry.original = value
      end
      rebuild(entry)
   elseif type(previous.__newindex) == "function" then
      previous.__newindex(t, key, value)
   elseif previous.__newindex then
      previous.__newindex[key] = value
   else
      rawset(t, key, value)
   end
end
setmetatable(_G, mt)

local function install(name, wrapper, target)
   local entries = by_target[target]
   if not entries then
      entries = {}
      by_target[target] = entries
   end

   local entry = entries[name]
   if not entry or (target ~= _G and target[name] ~= entry.dispatch) then
      local original = target[name]
      entry = new_entry(original)
      entries[name] = entry

      if target == _G then
         rawset(_G, name, nil)
      else
         target[name] = entry.dispatch
         if target == world_methods and original ~= nil then
            local global = callbacks[name]
            local alias = global and global.original or rawget(_G, name)
            if alias == original then _G[name] = entry.dispatch end
         end
      end
   end

   entry.wrappers[#entry.wrappers + 1] = wrapper
   rebuild(entry)
   return entry
end

-- Native methods are callable through world and through the plugin global.
-- An explicit target restricts the wrapper to that table.
local function wrap(name, wrapper, target)
   if target or not world_methods or type(world_methods[name]) ~= "function" then
      local entry = install(name, wrapper, target or _G)
      if target == _G then entry.global_only = true end
      return
   end

   -- If a plugin overrides the global and delegates to world, run this layer
   -- once. Other native hooks still see the actual call and its arguments.
   local forwarding = setmetatable({}, {__mode = "k"})
   local native = install(name, function(previous, ...)
      if forwarding[coroutine.running() or false] then return previous(...) end
      return wrapper(previous, ...)
   end, world_methods).dispatch

   local function finish(thread, ok, ...)
      forwarding[thread] = nil
      if not ok then error((...), 0) end
      return ...
   end

   local entry = install(name, function(previous, ...)
      if previous == native or forwarding[coroutine.running() or false] then return previous(...) end
      return wrapper(function(...)
         local thread = coroutine.running() or false
         if forwarding[thread] then return previous(...) end
         forwarding[thread] = true
         return finish(thread, pcall(previous, ...))
      end, ...)
   end, _G)
   entry.native = native
end

return {wrap = wrap}
