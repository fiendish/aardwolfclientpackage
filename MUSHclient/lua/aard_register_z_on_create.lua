local events = require "miniwindow_events"
local proxy = require "callback_proxy"
local monitor = "462b665ecb569efbf261422f"

local function check_registration(status, reason, detail)
   -- The monitor can load or be enabled after the window is created.
   if status ~= error_code.eOK and status ~= error_code.eNoSuchPlugin and status ~= error_code.ePluginDisabled then
      error(detail or reason, 2)
   end
end

local function register(win, name)
   local id = tostring(type(win) == "userdata" and name or win)
   -- Recreating an existing miniwindow keeps its stacking order.
   if type(win) == "userdata" then
      if win:WindowInfo(id, 22) == 0 then
         check_registration(win:CallPlugin(monitor, "registerMiniwindow", id))
      end
   elseif WindowInfo(id, 22) == 0 then
      check_registration(CallPlugin(monitor, "registerMiniwindow", id))
   end
end

events.on("WindowCreate", register)

local function register_existing_windows()
   check_registration(CallPlugin(monitor, "registerPluginWindows"))
end

register_existing_windows()
proxy.wrap("OnPluginBroadcast", function(previous, msg, id, name, text)
   if id == monitor and msg == 996 and text == "re-register z" then register_existing_windows() end
   if previous then return previous(msg, id, name, text) end
end)
