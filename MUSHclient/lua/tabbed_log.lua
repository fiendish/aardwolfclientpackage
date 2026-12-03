-- The name identifies the window and its saved settings. The title appears on the window.
-- A plugin can keep one unnamed log under its existing window ID and saved keys.
-- Supply the default window bounds in pixels. Saved dimensions take precedence.
-- Create the first log before OnPluginInstall so it receives the install callback.
-- MUSHclient calls the shared lifecycle handlers for all logs, then the plugin's custom callback.
-- Enable save_state in the plugin to write settings to disk.
-- Pass the plugin's button style directly. The plugin can save a user-selected style.
-- An explicit style uses the layout arguments and skips saved layout settings.
-- Pass nil for tab_utf8 to follow the world's output encoding.
-- Pass help_lines to show a help popup when the pointer is over the title bar's question mark.
-- Use addToTabs to append a message to a list of tab positions and redraw the log.
-- Pass a category string to addToTabs to share unread activity among the tabs receiving the message.
-- Also tell addToTab if the same message goes to the active tab.

require "mw_theme_base"
require "movewindow"
require "text_rect"
require "scrollbar"
require "serialize"
local ButtonBar = require "button_bar"
local callback_proxy = require "callback_proxy"

local TabbedLog = {}
local unshared_activity = ""
local windows = {}
TabbedLogWindows = {}
local installed = false

local function unread_group(positions)
   if #positions < 2 then return unshared_activity end
   table.sort(positions)
   local count = 1
   for i = 2, #positions do
      if positions[i] ~= positions[count] then
         count = count + 1
         positions[count] = positions[i]
      end
   end
   if count == 1 then return unshared_activity end
   return "," .. table.concat(positions, ",", 1, count) .. ","
end

local function restore_legacy_unread(activity, categories)
   -- Older saves record unread categories but do not record which tabs received them.
   if categories then
      for _, unread in pairs(categories) do
         if unread then return {[unshared_activity] = true} end
      end
   elseif activity then
      return {[unshared_activity] = true}
   end
end

local function register_plugin_callbacks()
   Theme.on_theme_loaded(function()
      if not installed then return end
      for _, log in ipairs(windows) do
         for _, tab in ipairs(log.tabs) do
            if tab.rect then tab.rect:set_bgcolor(Theme.PRIMARY_BODY) end
         end
         log.drawBackground()
         log.drawTabs()
      end
   end)

   for callback, method in pairs({
      OnPluginInstall = "install",
      OnPluginSaveState = "save",
      OnPluginClose = "close",
      OnPluginEnable = "show",
      OnPluginDisable = "hide",
   }) do
      callback_proxy.wrap(callback, function(previous, ...)
         for _, log in ipairs(windows) do
            log[method]()
         end
         if method == "install" then
            installed = true
         elseif method == "close" then
            installed = false
         end
         if previous then return previous(...) end
      end)
   end
end

function TabbedLog.new(name, title, file_suffix, num_tabs, first_tab, persist_history,
   default_x, default_y, default_width, default_height, tab_utf8, button_style, horizontal_gap, vertical_gap,
   left_margin, right_margin, top_margin, bottom_margin, columnar, fill_width, help_lines)
   assert(name == nil or (type(name) == "string" and #name > 0), "The log name must be a nonempty string")
   -- Encode the name for miniwindow IDs, Lua callback paths, and saved keys.
   local key = name and name:gsub(".", function(byte) return string.format("%02x", byte:byte()) end)
   local window_id = GetPluginID() .. (key and "_log_" .. key or "")
   local help_win = help_lines and window_id .. "_help"
   local prefix = key and "tabbed_log_" .. key .. "_" or ""
   local callback_key = "window_" .. window_id
   assert(not TabbedLogWindows[callback_key], "A tabbed log already uses this name")
   local callback_prefix = "TabbedLogWindows." .. callback_key .. "."
   local resize_down = callback_prefix .. "MouseDown"
   local resize_move = callback_prefix .. "ResizeMoveCallback"
   local resize_release = callback_prefix .. "ResizeReleaseCallback"
   title = title or name or "Log"
   file_suffix = file_suffix or (key and "_" .. key .. "Log.txt" or "Log.txt")
   local tabs = {}
   local state = {win = window_id, tabs = tabs, tab_utf8 = tab_utf8}
   local menu_items

   local function get_setting(setting)
      return GetVariable(prefix .. setting)
   end

   local function set_setting(setting, value)
      return SetVariable(prefix .. setting, value)
   end

   local function delete_setting(setting)
      return DeleteVariable(prefix .. setting)
   end

   local function save_button_setting(setting, value)
      if button_style ~= nil then return end
      if value == nil then
         check(delete_setting(setting))
      else
         check(set_setting(setting, value))
      end
   end

   local function restore_table(setting)
      local saved = get_setting(setting)
      if saved then
         local restored = {}
         setfenv(assert(loadstring(saved)), restored)()
         return restored[setting]
      end
   end

   local restoring_history = false
   local tab_layout_pending = true
   local button_bar
   local label_utf8
   local frame_width, frame_height, body_height
   local pending_resize_x, pending_resize_y
   state.default_width = assert(default_width, "A tabbed log needs a default width")
   state.default_height = assert(default_height, "A tabbed log needs a default height")
   state.default_x = default_x or 0
   state.default_y = default_y or 0
   state.default_font_name = "Dina"
   state.default_font_size = "8"
   state.default_log_file_size = 0 -- MB or 0 for no split

   state.width = tonumber(get_setting("WINDOW_WIDTH")) or state.default_width
   state.height = tonumber(get_setting("WINDOW_HEIGHT")) or state.default_height
   state.should_log_to_file = tonumber(get_setting("log_to_file")) == 1
   state.log_colour_codes = tonumber(get_setting("log_colour_codes")) or 1
   state.log_file_size = tonumber(get_setting("log_file_size")) or state.default_log_file_size

   local saved_names = restore_table("tabs_names") or {first_tab}
   local highlight_mode = tonumber(get_setting("tab_highlight_mode"))
   -- Older saves used one highlight mode per tab, including unnamed tabs.
   local saved_modes = not highlight_mode and restore_table("tabs_active_seen_highlight") or {}
   state.num_tabs = num_tabs or tonumber(get_setting("num_tabs")) or math.max(1, #saved_names, #saved_modes)
   state.current_tab = math.max(1, math.min(tonumber(get_setting("current_tab")) or 1, state.num_tabs))
   highlight_mode = highlight_mode or (saved_modes[state.current_tab] == 0 and 0 or 2)
   for i = 1, state.num_tabs do
      tabs[i] = {id = i, name = saved_names[i]}
   end
   local last_tab_id = #tabs

   state.window_title = get_setting("window_title") or title
   if state.window_title == "" then
      state.window_title = nil
   end

   local function set_tab_activity(tab, activity)
      button_bar:set_highlight(tab.id, activity)
      tab.activity = activity
   end

   local function tab_labels_use_utf8()
      if state.tab_utf8 ~= nil then return state.tab_utf8 end
      return GetOption("utf_8") == 1
   end

   local function clear_tab_activity(tab, recipient)
      if recipient then
         for group in pairs(tab.unread) do
            if group:find(recipient, 1, true) then tab.unread[group] = nil end
         end
         if next(tab.unread) then return end
      end
      tab.unread = nil
      set_tab_activity(tab, false)
      return true
   end

   local function forget_unread_recipient(position, removed)
      -- Saved groups also use tab positions. Remove an erased tab and shift positions after a deletion.
      for _, tab in ipairs(tabs) do
         if tab.unread then
            local groups = {}
            for group in pairs(tab.unread) do
               if group ~= unshared_activity then
                  local recipients = {}
                  for number in group:gmatch("%d+") do
                     local recipient = tonumber(number)
                     if recipient ~= position then
                        recipients[#recipients + 1] = removed and recipient > position and recipient - 1 or recipient
                     end
                  end
                  group = unread_group(recipients)
               end
               groups[group] = true
            end
            tab.unread = groups
         end
      end
   end

   local function append_message(tab, multiline_styles, links, group, active, shown_in_active_tab)
      tab.rect:addText(multiline_styles, links)
      if tab ~= active and (not shown_in_active_tab or highlight_mode == 0) then
         if tab.unread then
            tab.unread[group] = true
         else
            tab.unread = {[group] = true}
            set_tab_activity(tab, true)
            return true
         end
      end
      return false
   end

   local function has_tab_bar()
      return first_tab ~= nil or state.num_tabs > 1
   end

   local function resize_window(width, height, background)
      local status = WindowResize(state.win, width, height, background)
      if status ~= error_code.eOK then
         state.width, state.height = WindowInfo(state.win, 3), WindowInfo(state.win, 4)
         -- Restore the drawn bounds if the button bar already accepted the resize.
         if state.draw_right and has_tab_bar() then
            button_bar:set_bounds(state.draw_left, state.draw_top, state.draw_right)
         end
         check(status)
      end
      state.width, state.height = width, height
      state.drawBackground()
   end

   local function draw_log_contents()
      local rect = tabs[state.current_tab].rect
      -- Clamp the scroll position before the text updates the scrollbar.
      rect:setScroll(rect:getScroll(), true)
      rect:draw()
      BufferedRepaint()
   end

   local function draw_tabs_and_log()
      if has_tab_bar() then
         button_bar:draw()
      else
         button_bar:disable()
      end
      draw_log_contents()
   end

   local layout_log_contents

   local function apply_pending_resize()
      if pending_resize_x == nil then return end
      local x, y = pending_resize_x, pending_resize_y
      pending_resize_x, pending_resize_y = nil, nil
      if GetPluginVariable("c293f9e7f04dde889f65cb90", "lock_down_miniwindows") == "1" then
         return
      end
      local max_width = GetInfo(281) - WindowInfo(state.win, 10)
      local max_height = GetInfo(280) - WindowInfo(state.win, 11)
      local show_bar = has_tab_bar()
      local min_width = math.max(WindowTextWidth(state.win, "channels_font", title) + 2 * Theme.RESIZER_SIZE,
         frame_width + (show_bar and button_bar:minimum_width() or 0))
      local min_height = 3 * Theme.RESIZER_SIZE + 70
      if max_width < min_width or max_height < min_height then return end

      local width = math.max(min_width, math.min(max_width, state.start_width + x - state.startx))
      local height = math.max(min_height, math.min(max_height, state.start_height + y - state.starty))
      -- Block a narrower layout if it needs more height than the drag allows.
      local available_height = math.min(max_height, math.max(state.height, height)) - frame_height - body_height
      if available_height < 0 then return end
      if show_bar then
         local right = state.draw_left + width - frame_width - 1
         local max_bottom = state.draw_top + available_height - 1
         if not button_bar:set_bounds(state.draw_left, state.draw_top, right, max_bottom) then return end
      end
      local bar_height = show_bar and button_bar:height() or 0
      height = math.max(height, frame_height + body_height + bar_height)
      resize_window(width, height, 0x00ff00)
      layout_log_contents(true) -- Rewrap once when the drag ends.
      draw_tabs_and_log()
   end

   local function create_button_bar(on_left_click, on_right_click)
      local bar = ButtonBar.new(state.win, "channels_font", "toggle", true, button_style, on_left_click, on_right_click)
      if button_style ~= nil then
         bar:set_horizontal_gap(horizontal_gap)
         bar:set_vertical_gap(vertical_gap)
         bar:set_margin("left", left_margin)
         bar:set_margin("right", right_margin)
         bar:set_margin("top", top_margin)
         bar:set_margin("bottom", bottom_margin)
         bar:set_columnar(columnar)
         bar:set_fill_width(fill_width)
         return bar
      end
      for _, edge in ipairs({"left", "right", "top", "bottom"}) do
         local saved = get_setting("tab_margin_" .. edge)
         if saved then
            local margin = assert(tonumber(saved), "Invalid saved " .. edge .. " margin: " .. saved)
            bar:set_margin(edge, margin)
         end
      end
      local saved_gap = get_setting("tab_gap")
      if saved_gap then
         bar:set_horizontal_gap(assert(tonumber(saved_gap), "Invalid saved horizontal button gap: " .. saved_gap))
      end
      local saved_vertical_gap = get_setting("tab_vertical_gap")
      if saved_vertical_gap then
         bar:set_vertical_gap(assert(tonumber(saved_vertical_gap), "Invalid saved vertical button gap: " .. saved_vertical_gap))
      end
      -- Keep widths saved before the Columnar setting was added.
      local saved_column_width = get_setting("tab_fixed_width")
      if saved_column_width then
         bar:set_column_width(assert(tonumber(saved_column_width), "Invalid saved column width: " .. saved_column_width))
      end
      local saved_columnar = get_setting("tab_columnar")
      assert(saved_columnar == nil or saved_columnar == "0" or saved_columnar == "1",
         "Invalid saved Columnar setting: " .. tostring(saved_columnar))
      bar:set_columnar(saved_columnar == "1" or (saved_columnar == nil and saved_column_width ~= nil))
      local saved_fill_width = get_setting("tab_fill_width")
      if saved_fill_width then
         assert(saved_fill_width == "0" or saved_fill_width == "1", "Invalid saved tab fill width: " .. saved_fill_width)
         bar:set_fill_width(saved_fill_width == "1")
      end
      return bar
   end

   -- Public interface.
   function state.clearTab(position)
      if position == nil then
         position = state.current_tab or 1
      elseif type(position) == "string" then
         position = state.findTab(position)
      end
      local tab = tabs[position]
      if tab and tab.rect then
         tab.rect:clear(false)
         clear_tab_activity(tab)
         forget_unread_recipient(position, false)
         draw_tabs_and_log()
      else
         ColourNote("white", "red", title..": Tab not found.")
         BufferedRepaint()
      end
      SaveState()
   end

   function state.makeRect(i)
      local tab = tabs[i]
      local rect = TextRect.new(state.win, "tr"..tab.id, state.tr_left, state.tr_top, state.tr_right,
         state.tr_bottom, 1000, true, Theme.PRIMARY_BODY, 3, state.font_name, state.font_size)
      tab.rect = rect
      local scrollbar = ScrollBar.new(state.win, "sb"..tab.id, state.tr_right, state.tr_top,
         state.draw_right, state.tr_bottom - Theme.RESIZER_SIZE + 1)
      tab.scrollbar = scrollbar

      rect:addUpdateCallback(scrollbar, scrollbar.setScroll)
      scrollbar:addUpdateCallback(rect, rect.setScroll)

      rect:setExternalMenuFunction(state.extend_rightclick_menu)

      if state.temp_tabs_data and state.temp_tabs_data[i] then
         local saved = state.temp_tabs_data[i]
         rect:deserializeContents(saved.contents, true)
         tab.unread = saved.unread or restore_legacy_unread(saved.activity, saved.activity_by_category)
         state.temp_tabs_data[i] = nil
      elseif persist_history and (not name or restoring_history) then
         local saved = get_setting("tab_history_" .. i)
         if saved then
            rect:deserializeContents(utils.decompress(utils.base64decode(saved)), true)
         end
      end
      set_tab_activity(tab, tab.unread ~= nil)
   end

   function state.addLogTab(name, activity)
      last_tab_id = last_tab_id + 1
      local tab = {id = last_tab_id, name = name}
      tabs[#tabs + 1] = tab
      state.num_tabs = #tabs
      button_bar:add(tab.id, tab.name, label_utf8)
      if activity then tab.unread = {[unshared_activity] = true} end
      if activity ~= nil then set_tab_activity(tab, activity) end
      tab_layout_pending = true
      return state.num_tabs
   end

   function state.nameTab(position, name)
      if position >= 1 and position <= state.num_tabs then
         local tab = tabs[position]
         name = Trim(name or "")
         tab.name = name ~= "" and name or nil
         button_bar:rename(tab.id, tab.name, label_utf8)
         state.drawTabs()
         return position
      end
   end

   function state.removeLogTab(position)
      assert(state.num_tabs > 1, "The log needs at least one tab")
      position = position or state.current_tab
      local tab = assert(tabs[position], "Invalid log tab")
      local current_tab = state.current_tab
      if tab.rect then
         tab.rect:destroy()
         tab.scrollbar:unInit()
      end
      button_bar:remove(tab.id)
      table.remove(tabs, position)
      forget_unread_recipient(position, true)
      if persist_history then
         delete_setting("tab_history_" .. state.num_tabs)
      end
      state.num_tabs = #tabs
      if position == current_tab then
         state.setTab(position)
      else
         state.current_tab = position < current_tab and current_tab - 1 or current_tab
         state.drawTabs()
         Repaint()
      end
   end

   function state.findTab(name_or_number)
      local query = tostring(name_or_number)
      local upper_query = query:upper()
      for i, tab in ipairs(tabs) do
         local name = tab.name
         if name and name:upper() == upper_query then return i end
      end

      -- A numeric tab name takes precedence over a position.
      local position = tonumber(query)
      if position and position >= 1 and position <= state.num_tabs
         and position == math.floor(position) and tostring(position) == query then
         return position
      end
   end

   function state.setTabByName(name)
      if type(name) ~= "string" then
         return
      end

      local tab = state.findTab(name)
      if tab then
         state.setTab(tab)
      end
   end

   local function set_tab(i, bar_is_current)
      if tab_layout_pending then
         state.layoutLogContents()
         bar_is_current = false
      end
      local previous = tabs[state.current_tab]
      if previous and previous.rect then
         previous.rect:unInit()
         previous.scrollbar:unInit()
      end
      state.current_tab = math.min(math.max(i, 1), state.num_tabs)
      local tab = tabs[state.current_tab]
      clear_tab_activity(tab)
      if bar_is_current then
         draw_log_contents()
      else
         button_bar:select(tab.id)
         state.drawTabs()
      end
      Repaint()
      return state.current_tab
   end

   function state.setTab(i)
      if type(i) == "number" then return set_tab(i) end
   end

   function state.nextTab()
      local prev_tab = state.current_tab
      if prev_tab == state.setTab(state.current_tab+1) then
         state.setTab(1)
      end
   end

   function state.prevTab()
      local prev_tab = state.current_tab
      if prev_tab == state.setTab(state.current_tab-1) then
         state.setTab(state.num_tabs)
      end
   end

   function state.tab_scroll_to_end()
      local rect = tabs[state.current_tab].rect
      rect:setScroll(rect.num_wrapped_lines - rect.rect_lines + 1, true)
      rect:draw()
      BufferedRepaint()
   end

   function state.reset_aard()
      state.font_name = state.default_font_name
      state.font_size = state.default_font_size
      WindowPosition(state.win, state.default_x, state.default_y, 0, 18)
      WindowResize(state.win, state.default_width, state.default_height, Theme.SECONDARY_BODY)
      Repaint() -- hack because WindowPosition doesn't immediately update coordinates
      SaveState()
      state.install()
   end

   function state.install()
      state.init()
      state.setUpDisplay()
      state.show()
   end

   function layout_log_contents(defer_rewrap)
      local bar_height = 0
      if has_tab_bar() then
         local utf8 = tab_labels_use_utf8()
         if utf8 ~= label_utf8 then
            label_utf8 = utf8
            for _, tab in ipairs(tabs) do button_bar:rename(tab.id, tab.name, utf8) end
         end
         local interior_width = state.draw_right - state.draw_left + 1
         local bar_width = math.max(interior_width, button_bar:minimum_width())
         bar_height = button_bar:height(bar_width)
         local required_bottom = state.draw_top + bar_height + body_height
         if bar_width > interior_width or required_bottom > state.draw_bottom then
            local extra_height = math.max(0, required_bottom - state.draw_bottom)
            local height = WindowInfo(state.win, 4) + extra_height
            resize_window(bar_width + frame_width, height, Theme.SECONDARY_BODY)
            if extra_height > 0 then
               local client_height = GetInfo(280)
               local flags = WindowInfo(state.win, 8)
               local top = math.max(0, client_height - height)
               if client_height > 0 and bit.test(flags, miniwin.create_absolute_location) and WindowInfo(state.win, 2) > top then
                  check(WindowPosition(state.win, WindowInfo(state.win, 1), top, WindowInfo(state.win, 7), flags))
               end
            end
         end
         if button_bar.width ~= bar_width or button_bar.left ~= state.draw_left or button_bar.top ~= state.draw_top then
            assert(button_bar:set_bounds(state.draw_left, state.draw_top, state.draw_right,
               state.draw_bottom - body_height - 1), "Could not fit the log's buttons")
         end
      end
      local top = state.draw_top + bar_height
      local right = state.draw_right - Theme.RESIZER_SIZE + 1
      local bottom = state.draw_bottom - 1
      if state.tr_left == state.draw_left and state.tr_top == top and state.tr_right == right and state.tr_bottom == bottom
         and not tab_layout_pending then
         return
      end
      state.tr_left, state.tr_top, state.tr_right, state.tr_bottom = state.draw_left, top, right, bottom
      for i, tab in ipairs(tabs) do
         local rect = tab.rect
         if rect then
            local top_changed = rect.top ~= state.tr_top
            local rewrap = not defer_rewrap and rect.width ~= right - state.draw_left
            local at_end = rect.end_line == rect.num_wrapped_lines
            rect:setRect(state.tr_left, state.tr_top, state.tr_right, state.tr_bottom)
            if rewrap then rect:reWrapLines() end
            if top_changed or rewrap then
               rect:setScroll(at_end and rect.num_wrapped_lines or rect:getScroll(), true)
            end
            tab.scrollbar:setRect(state.tr_right, state.tr_top, state.draw_right, state.tr_bottom-Theme.RESIZER_SIZE+1)
         else
            state.makeRect(i)
         end
      end
      state.temp_tabs_data = nil
      restoring_history = false
      tab_layout_pending = false
   end

   function state.layoutLogContents()
      layout_log_contents(false)
   end

   function state.init ()
      state.win = window_id

      if button_bar then
         button_bar:destroy()
      end
      local current = tabs[state.current_tab]
      if current.rect then
         current.rect:unInit()
         current.scrollbar:unInit()
      end

      local fonts = utils.getfontfamilies ()

      if not fonts.Dina then
         AddFont(GetInfo (66) .. "\\Dina.fon")
      end

      local window = movewindow.install(state.win, miniwin.pos_top_right, miniwin.create_absolute_location,
         false, nil, nil,
         {x=state.default_x, y=state.default_y})
      WindowCreate(state.win, window.window_left, window.window_top, state.width, state.height,
         window.window_mode, window.window_flags, Theme.SECONDARY_BODY)

      WindowAddHotspot(state.win, state.win.."_resize", state.width-Theme.RESIZER_SIZE, state.height-Theme.RESIZER_SIZE, state.width, state.height, nil, nil, resize_down, nil, nil, "", 6, 0)
      WindowDragHandler(state.win, state.win.."_resize", resize_move, resize_release, 0)

      WindowShow(state.win, true)

      state.font_name = get_setting("font_name") or state.default_font_name
      state.font_size = tonumber(get_setting("font_size")) or state.default_font_size

      WindowFont(state.win, "channels_font", state.font_name, state.font_size, false, false, false, false, 0)

      for _, tab in ipairs(tabs) do
         tab.rect, tab.scrollbar = nil, nil
         tab.unread = tab.activity and {[unshared_activity] = true} or nil
      end
      restoring_history = true
      tab_layout_pending = true
      local function select_clicked_tab(position)
         if position == state.current_tab then return end
         local bar_is_current = true
         if highlight_mode == 2 then
            local recipient = "," .. position .. ","
            for i, tab in ipairs(tabs) do
               if i ~= position and tab.unread and clear_tab_activity(tab, recipient) then bar_is_current = false end
            end
         end
         set_tab(position, bar_is_current)
      end
      button_bar = create_button_bar(
         function(_, _, position) select_clicked_tab(position) end,
         function(_, position)
            select_clicked_tab(position)
            tabs[state.current_tab].rect:rightClickMenu()
         end)
      label_utf8 = tab_labels_use_utf8()
      for _, tab in ipairs(tabs) do button_bar:add(tab.id, tab.name, label_utf8) end
      button_bar:select(current.id)

      if persist_history then
         local saved_unread = restore_table("tabs_unread")
         if saved_unread then
            for i, tab in ipairs(tabs) do tab.unread = saved_unread[i] end
            return
         end
         local previous_activity = restore_table("tabs_activity")
         if previous_activity then
            local saved_categories = restore_table("tabs_activity_by_category")
            for i, tab in ipairs(tabs) do
               tab.unread = restore_legacy_unread(previous_activity[i], saved_categories and saved_categories[i])
            end
            return
         end
         -- A new world has no tab names saved with a previous theme reload.
         if not get_setting("tabs_names") then return end
      end

      -- The Communication Log and older Immfo versions use this file for theme reloads.
      local f, err, errno = io.open(state.tmpfile, "r")
      if f then
         local saved = assert(f:read("*a"))
         assert(f:close())
         state.temp_tabs_data = assert(loadstring("return " .. saved))()
         assert(os.remove(state.tmpfile))
      elseif errno ~= 2 then -- No saved history on a normal startup.
         error(err)
      end
   end

   function state.drawTabs()
      state.layoutLogContents()
      draw_tabs_and_log()
   end

   function state.get_tab_style()
      return button_bar.style
   end

   function state.set_tab_style(style)
      if button_bar:set_style(style) then
         state.drawTabs()
      end
   end

   function state.get_button_margin(edge)
      return button_bar:get_margin(edge)
   end

   function state.set_button_margin(edge, margin)
      if button_bar:get_margin(edge) == margin then return end
      button_bar:set_margin(edge, margin)
      state.drawTabs()
      save_button_setting("tab_margin_" .. edge, margin)
   end

   function state.get_horizontal_button_gap()
      return button_bar.horizontal_gap
   end

   function state.set_horizontal_button_gap(gap)
      if button_bar.horizontal_gap == gap then return end
      button_bar:set_horizontal_gap(gap)
      state.drawTabs()
      save_button_setting("tab_gap", gap)
   end

   state.get_tab_gap = state.get_horizontal_button_gap
   state.set_tab_gap = state.set_horizontal_button_gap

   function state.get_vertical_button_gap()
      return button_bar.vertical_gap
   end

   function state.set_vertical_button_gap(gap)
      if button_bar.vertical_gap == gap then return end
      button_bar:set_vertical_gap(gap)
      state.drawTabs()
      save_button_setting("tab_vertical_gap", gap)
   end

   function state.get_columnar()
      return button_bar.columnar == true
   end

   function state.set_columnar(enabled)
      button_bar:set_columnar(enabled)
      state.drawTabs()
      save_button_setting("tab_columnar", enabled and "1" or "0")
   end

   function state.get_column_width()
      return button_bar.column_width
   end

   function state.set_column_width(width)
      if button_bar.column_width == width then return end
      button_bar:set_column_width(width)
      state.drawTabs()
      -- Save the mode before the first width change so a width alone identifies legacy settings.
      if button_style == nil and not get_setting("tab_columnar") then
         check(set_setting("tab_columnar", state.get_columnar() and "1" or "0"))
      end
      save_button_setting("tab_fixed_width", width)
   end

   function state.get_tab_fill_width()
      return button_bar.fill_width == true
   end

   function state.set_tab_fill_width(enabled)
      button_bar:set_fill_width(enabled)
      draw_tabs_and_log()
      save_button_setting("tab_fill_width", enabled and "1" or "0")
   end

   local function show_help(_, hotspot)
      if not WindowInfo(help_win, 1) then
         check(WindowCreate(help_win, 0, 0, 1, 1, miniwin.pos_top_left, miniwin.create_absolute_location, Theme.SECONDARY_BODY))
         require("miniwindow_z_order").set(help_win, "top")
      end
      check(WindowFont(help_win, "channels_font", state.font_name, state.font_size, false, false, false, false, 0))
      local window_left = WindowInfo(state.win, 10)
      local window_top = WindowInfo(state.win, 11)
      local cursor_gap = 32
      local left = window_left + WindowHotspotInfo(state.win, hotspot, 1) - cursor_gap
      local right = window_left + WindowHotspotInfo(state.win, hotspot, 3) + cursor_gap
      local above = window_top + WindowHotspotInfo(state.win, hotspot, 2) - cursor_gap
      local below = window_top + WindowHotspotInfo(state.win, hotspot, 4) + cursor_gap
      Theme.Popup(help_win, "channels_font", help_lines, left - 1, window_top, left, right, above, below)
   end

   local function hide_help()
      if help_win and WindowInfo(help_win, 5) then check(WindowShow(help_win, false)) end
   end

   function state.drawBackground ()
      state.draw_left, state.draw_top, state.draw_right, state.draw_bottom = Theme.DressWindow(state.win, "channels_font", state.window_title, nil)
      frame_width = WindowInfo(state.win, 3) - (state.draw_right - state.draw_left + 1)
      frame_height = WindowInfo(state.win, 4) - (state.draw_bottom - state.draw_top)
      body_height = math.max(Theme.TextHeight(state.win, "channels_font") + 6, 3 * Theme.RESIZER_SIZE + 10)
      Theme.AddResizeTag(state.win, 2, nil, nil, resize_down, resize_move, resize_release)
      if help_win then
         if state.window_title then
            local font = "channels_font"
            local height = WindowFontInfo(state.win, font, 1)
            local x = state.width - WindowTextWidth(state.win, font, "?") - 6
            local y = math.max(2, (state.draw_top - height) / 2)
            local right = Theme.DrawTextBox(state.win, font, x - 1, y - 2, "?", false, false)
            if WindowHotspotInfo(state.win, "<help>", 1) then
               check(WindowMoveHotspot(state.win, "<help>", x - 3, y - 4, right + 4, y + height))
            else
               check(WindowAddHotspot(state.win, "<help>", x - 3, y - 4, right + 4, y + height,
                  callback_prefix .. "ShowHelp", callback_prefix .. "HideHelp", "", "", "", "", miniwin.cursor_help, 0))
            end
         elseif WindowHotspotInfo(state.win, "<help>", 1) then
            hide_help()
            check(WindowDeleteHotspot(state.win, "<help>"))
         end
      end
   end

   function state.ResizeMoveCallback ()
      pending_resize_x, pending_resize_y = WindowInfo(state.win, 17), WindowInfo(state.win, 18)
      if (utils.timer() - state.lastRefresh > 0.0333) then
         apply_pending_resize()
         state.lastRefresh = utils.timer()
      end
   end

   function state.ResizeReleaseCallback ()
      apply_pending_resize()

      for _, tab in ipairs(tabs) do
         tab.rect:reWrapLines()
      end

      draw_log_contents()

      WindowMoveHotspot(state.win, state.win.."_resize", state.draw_right-Theme.RESIZER_SIZE, state.draw_bottom-Theme.RESIZER_SIZE, 0, 0)
   end

   function state.setUpDisplay ()
      resize_window(state.width, state.height, 0x00ff00)
      state.drawTabs()
   end

   function state.close()
      if not button_bar then return end
      if help_win and WindowInfo(help_win, 1) then check(WindowDelete(help_win)) end
      button_bar:destroy()
      movewindow.save_state(state.win)
      WindowDelete(state.win)
      if Theme.is_reloading and not persist_history then
         local history = {}
         for i, tab in ipairs(tabs) do
            if tab.rect then
               history[i] = {
                  contents = tab.rect:serializeContents(),
                  unread = tab.unread,
               }
            end
         end
         local f = assert(io.open(state.tmpfile, "w"))
         assert(f:write(serialize.save_simple(history)))
         assert(f:close())
      end
   end

   function state.show()
      WindowShow(state.win, true)
   end

   function state.hide()
      hide_help()
      WindowShow(state.win, false)
   end

   function state.save()
      if not button_bar then return end
      set_setting("font_name", state.font_name)
      set_setting("font_size", state.font_size)
      if WindowInfo(state.win, 3) and WindowInfo(state.win, 4) then
         movewindow.save_state(state.win)
         state.width = WindowInfo(state.win, 3)
         state.height = WindowInfo(state.win, 4)
      end
      set_setting("WINDOW_WIDTH", state.width)
      set_setting("WINDOW_HEIGHT", state.height)
      set_setting("log_to_file", state.should_log_to_file and 1 or 0)
      set_setting("log_file_size", state.log_file_size)
      set_setting("log_colour_codes", state.log_colour_codes)
      set_setting("current_tab", state.current_tab)
      local names = {}
      for i, tab in ipairs(tabs) do
         names[i] = tab.name
      end
      set_setting("tabs_names", serialize.save("tabs_names", names))
      if not num_tabs then set_setting("num_tabs", state.num_tabs) end
      set_setting("tab_highlight_mode", highlight_mode)
      set_setting("window_title", state.window_title or "")
      if persist_history then
         local unread = {}
         for i, tab in ipairs(tabs) do
            if tab.rect then
               -- Plugin state is XML, so encode the compressed bytes as text.
               local contents = utils.compress(tab.rect:serializeContents(), 1)
               check(set_setting("tab_history_" .. i, utils.base64encode(contents)))
            end
            unread[i] = tab.unread
         end
         check(set_setting("tabs_unread", serialize.save("tabs_unread", unread)))
      end
   end

   function state.sanitize_filename(str)
      str = string.gsub(str, "[^%w%s()_-]", "")
      return Trim(str or "")
   end

   function state.logToFile(multiline_styles, prefix)
      local log_text

      if state.log_colour_codes == 0 then
         log_text = strip_colours_from_styles(multiline_styles)
      else
         log_text = StylesToColours(multiline_styles)
      end

      local directory = GetInfo(58):gsub("^.\\", GetInfo(56))
      local basename = state.sanitize_filename(GetInfo(2))..file_suffix
      local filename = directory..basename
      local f, err = io.open(filename, "a+")
      if f then
         assert(f:write((prefix or "")..log_text.."\n"))
         local split = state.log_file_size > 0 and assert(f:seek("end")) >= state.log_file_size * 1048576
         assert(f:close())
         if split then
            local archive_prefix = directory .. os.time() .. "-"
            local archive = archive_prefix .. basename
            local number = 1
            while true do
               local renamed, reason, errno = os.rename(filename, archive)
               if renamed then break end
               if errno ~= 17 then error(reason) end -- EEXIST: this archive name is in use.
               number = number + 1
               archive = archive_prefix .. number .. "-" .. basename
            end
         end
      else
         ColourNote("white", "red", title.." could not open the log file." )
         ColourNote("white", "red", err)
         ColourNote("white", "red", "Check the log directory or turn off file logging in "..title..".")
      end
   end

   function state.addToTab(multiline_styles, position, links, _, shown_in_active_tab)
      if position >= 1 and position <= state.num_tabs then
         local redraw = tab_layout_pending
         if redraw then state.layoutLogContents() end
         local tab = tabs[position]
         local active = tabs[state.current_tab]
         if append_message(tab, multiline_styles, links, unshared_activity, active, shown_in_active_tab) then redraw = true end
         if tab == active then draw_log_contents() end
         return redraw and 1 or 0
      end
      return -1
   end

   function state.addToTabs(multiline_styles, positions, links, category)
      local shown_in_active_tab = false
      for _, position in ipairs(positions) do
         if position == state.current_tab then
            shown_in_active_tab = true
            break
         end
      end

      local group = unshared_activity
      if category and category ~= "" and #positions > 1 and (not shown_in_active_tab or highlight_mode == 0) then
         local recipients = {}
         for _, position in ipairs(positions) do
            if tabs[position] then recipients[#recipients + 1] = position end
         end
         group = unread_group(recipients)
      end
      local redraw = tab_layout_pending
      if redraw then state.layoutLogContents() end
      local active = tabs[state.current_tab]
      for _, position in ipairs(positions) do
         local tab = tabs[position]
         if tab and append_message(tab, multiline_styles, links, group, active, shown_in_active_tab) then
            redraw = true
         end
      end
      if redraw then
         state.drawTabs()
      elseif shown_in_active_tab then
         draw_log_contents()
      end
   end

   function state.MouseDown(flags, hotspot_id)
      if (hotspot_id == state.win.."_resize") then
         pending_resize_x, pending_resize_y = nil, nil
         state.startx, state.starty = WindowInfo (state.win, 17), WindowInfo (state.win, 18)
         state.start_width, state.start_height = WindowInfo(state.win, 3), WindowInfo(state.win, 4)
      end
   end


   function state.set_menu_items(callback)
      -- The callback can return window items, player items, extra file logging options, and current-tab items.
      menu_items = callback
   end

   function state.extend_rightclick_menu()
      local menu_strings = {}
      local menu_functions = {}
      local function add_items(items)
         for _, item in ipairs(items) do
            table.insert(menu_strings, item[1])
            if type(item[2]) == "function" then
               table.insert(menu_functions, item[2])
            end
         end
      end

      local window_items, player_items, file_items, tab_items
      if menu_items then window_items, player_items, file_items, tab_items = menu_items(state) end
      if tab_items then add_items(tab_items) end
      add_items({
         {
            "Clear Tab",
            function()
               state.clearTab()
            end
         },
         {"-", ""},
      })
      if window_items then add_items(window_items) end
      add_items({
         {
            "Configure Font",
            function()
               state.wanted_font = utils.fontpicker(state.font_name, state.font_size)
               if state.wanted_font then
                  state.font_name = state.wanted_font.name
                  state.font_size = state.wanted_font.size
                  set_setting("font_name", state.font_name)
                  set_setting("font_size", state.font_size)
                  WindowFont(state.win, "channels_font", state.font_name, state.font_size, false, false, false, false, 0)
                  for _, tab in ipairs(tabs) do
                     tab.rect:loadFont(state.font_name, state.font_size)
                     tab.rect:reWrapLines()
                  end
                  state.setUpDisplay()
               end
               SaveState()
            end
         },
         {">Logging to File", ""},
         {
            state.should_log_to_file and "Disable" or "Enable",
            function()
               state.should_log_to_file = not state.should_log_to_file
               set_setting("log_to_file", state.should_log_to_file and 1 or 0)
               if not state.should_log_to_file then
                  ColourNote("yellow", "", "Logging to file is now DISABLED.")
               else
                  ColourNote("yellow", "", "Logging to file is now ENABLED.")
               end
               SaveState()
            end
         },
         {
            ((state.log_colour_codes == 1) and "+" or "").."Log with Color Codes",
            function()
               state.log_colour_codes = (((0 == state.log_colour_codes) and 1) or 0)
               set_setting("log_colour_codes", state.log_colour_codes)
               if state.log_colour_codes == 0 then
                  ColourNote("yellow", "", "Color codes will be stripped from the log file.")
               else
                  ColourNote("yellow", "", "Color codes will be included in the log file.")
               end
               SaveState()
            end
         },
      })
      if file_items then add_items(file_items) end
      add_items({
         {"-", ""},
         {
            "Set Log File Split Size ("..((state.log_file_size == 0) and "None" or (tostring(state.log_file_size).."MB"))..")",
            function()
               local ls = nil
               while not ls do
                  ls = utils.inputbox("Input a size in MB. (0 for None)", "Log File Split Size", state.log_file_size, "", 10, {prompt_height = 16, box_width = 180, box_height = 130, reply_width = 40, reply_height = 20})
                  if not ls then
                     return
                  end
                  ls = tonumber(ls)
               end
               state.log_file_size = ls
               if state.log_file_size == 0 then
                  ColourNote("yellow", "", "Log file will not be split.")
               else
                  ColourNote("yellow", "", "Log files will be split at "..state.log_file_size.." MB.")
               end
               check(SaveState())
            end
         },
         {"<", ""},
         {">Tab Highlighting On New Messages", ""},
         {
            ((highlight_mode == 0) and "+" or "").."Always Highlight On New Message If Not Active",
            function()
               highlight_mode = 0
               SaveState()
            end
         },
         {
            ((highlight_mode == 2) and "+" or "").."Highlight If New Message Not Shown In Active Tab",
            function()
               highlight_mode = 2
               SaveState()
            end
         },
         {"<", ""},
         {"-", ""},
         {
            "Bring to Front",
            function()
               CallPlugin("462b665ecb569efbf261422f","boostMe", state.win)
               SaveState()
            end
         },
         {
            "Send to Back",
            function()
               CallPlugin("462b665ecb569efbf261422f","dropMe", state.win)
               SaveState()
            end
         },
         {
            "Show/Hide Titlebar",
            function()
               if state.window_title == nil then
                  state.window_title = title
              else
                  state.window_title = nil
              end
              state.setUpDisplay()
              SaveState()
            end
         }
      })
      if player_items then
         add_items({{"-", ""}})
         add_items(player_items)
      end
      return table.concat(menu_strings, "|"), menu_functions
   end

   state.lastRefresh = 0
   state.tmpfile = GetInfo(66) .. window_id .. "_temp_data.txt"

   if #windows == 0 then register_plugin_callbacks() end
   TabbedLogWindows[callback_key] = {
      ShowHelp = help_lines and show_help,
      HideHelp = help_lines and hide_help,
      MouseDown = state.MouseDown,
      ResizeMoveCallback = state.ResizeMoveCallback,
      ResizeReleaseCallback = state.ResizeReleaseCallback,
   }
   windows[#windows + 1] = state
   if installed then state.install() end
   return state
end

return TabbedLog
