-- Install the native hooks once. A local saved after this module loads
-- also calls listeners added later. Earlier locals keep the native function.
local proxy = require "callback_proxy"
local events = {}

for _, name in ipairs({"WindowCreate", "WindowDelete", "WindowFont", "WindowAddHotspot",
                       "WindowDeleteHotspot", "WindowDeleteAllHotspots"}) do
   local handlers = {}
   proxy.wrap(name, function(previous, win, ...)
      local status = previous(win, ...)
      if status == error_code.eOK then
         -- Update widget state before earlier listeners can call another plugin.
         for i = #handlers, 1, -1 do
            handlers[i](win, ...)
         end
      end
      return status
   end, world)
   events[name] = handlers
end

local function on(name, handler)
   local handlers = assert(events[name], "Unknown miniwindow event: " .. name)
   handlers[#handlers + 1] = handler
end

return {on = on}
