require "mw_theme_base"
require "movewindow"
local callback_proxy = require "callback_proxy"
local window_snap = require "window_snap"

local z_order_monitor = "462b665ecb569efbf261422f"

-- MUSHclient uses this global name to dispatch hotspot callbacks.
ThemedWindowClass = {
   title_font = "window_title_font",
   min_drag_width = 100,
   min_drag_height = 50,
   resize_buttons = miniwin.hotspot_got_lh_mouse,
   last_resize_draw = 0,
   hotspot_map = {},
   window_map = {},
}

-- Keep the old names usable when plugins read or change a window field.
local window_aliases = {
   is_temporary = "is_closeable",
   do_after_resizing = "draw_body",
   do_while_resizing = "draw_body_while_resizing",
}

function ThemedWindowClass:__index(key)
   local alias = window_aliases[key]
   if alias then return self[alias] end
   return getmetatable(self)[key]
end

function ThemedWindowClass:__newindex(key, value)
   rawset(self, window_aliases[key] or key, value)
end

function ThemedWindowClass.RightClickMenuCallback(flags, hotspot_id, win_id)
   if bit.band(flags, miniwin.hotspot_got_rh_mouse) ~= 0 then
      local window = ThemedWindowClass.hotspot_map[hotspot_id] or ThemedWindowClass.window_map[win_id]
      window:right_click_menu(hotspot_id)
      return true
   end
   return false
end

function ThemedWindowClass.LeftButtonOnlyCallback(flags, hotspot_id, win_id)
   if bit.band (flags, miniwin.hotspot_got_rh_mouse) ~= 0 then
      return true
   end
   return false
end

function ThemedWindowClass:create_window(background, flags, overrides)
   local drag_area_handlers = {dragrelease = self.SavePositionAfterDrag}
   if self.right_click_menu then
      drag_area_handlers.mouseup = self.RightClickMenuCallback
      drag_area_handlers.mousedown = self.LeftButtonOnlyCallback
      drag_area_handlers.dragmove = self.LeftButtonOnlyCallback
   end
   for name, handler in pairs(overrides or {}) do
      drag_area_handlers[name] = handler
   end

   self.width = (self.resizer_type ~= nil and tonumber(GetVariable("themed_miniwindow_width"..self.id))) or self.default_width
   self.height = (self.resizer_type ~= nil and tonumber(GetVariable("themed_miniwindow_height"..self.id))) or self.default_height
   self.windowinfo = movewindow.install(self.id, miniwin.pos_top_right, flags, false, nil, drag_area_handlers,
      {x = self.default_left_position, y = self.default_top_position})
   return WindowCreate(self.id, self.windowinfo.window_left, self.windowinfo.window_top,
      self.width, self.height, self.windowinfo.window_mode, self.windowinfo.window_flags, background)
end

function ThemedWindowClass:_save_window_setting(name, value)
   SetVariable("themed_miniwindow_" .. name .. self.id, value)
end

function ThemedWindowClass:_save_position()
   movewindow.save_state(self.id)
end

function ThemedWindowClass:save_geometry()
   local width, height = WindowInfo(self.id, 3), WindowInfo(self.id, 4)
   if width and height then
      self:_save_position()
      self:_save_window_setting("width", width)
      self:_save_window_setting("height", height)
   end
end

ThemedWindowClass._save_configuration = ThemedWindowClass.save_geometry

function ThemedWindowClass:reset()
   check(WindowPosition(self.id, self.default_left_position, self.default_top_position, 0, 18 + (self.create_flags or 0)))
   self:resize(self.default_width, self.default_height)
   Repaint() -- Apply both the new position and the final size.
   self:save_geometry()
end

function ThemedWindowClass:show()
   self:draw()
   check(WindowShow(self.id, true))
end

function ThemedWindowClass:hide()
   self:_hide_help()
   WindowShow(self.id, false)
end

function ThemedWindowClass.SavePositionAfterDrag(flags, hotspot_id, win_id)
   if bit.band(flags, miniwin.hotspot_got_rh_mouse) ~= 0 then return true end
   movewindow.save_state(win_id)
   return false
end

function ThemedWindowClass:draw_frame(title, alignment, boxwidth)
   self.bodyleft, self.bodytop, self.bodyright, self.bodybottom = Theme.DressWindow(
      self.id, self.title_font, title, alignment, boxwidth, self.drag_cursor, self.drag_tooltip)
   if self.resizer_type then
      self.hotspot_map[self.id.."_resize"] = self
      Theme.AddResizeTag(self.id, self.resizer_type, nil, nil, "ThemedWindowClass.ResizeMouseDownCallback",
         "ThemedWindowClass.ResizeMoveCallback", "ThemedWindowClass.ResizeReleaseCallback", true)
   else
      self.hotspot_map[self.id.."_resize"] = nil
   end
end

function ThemedWindowClass:bring_to_front()
   CallPlugin(z_order_monitor, "boostMe", self.id)
end

function ThemedWindowClass:send_to_back()
   CallPlugin(z_order_monitor, "dropMe", self.id)
end

function ThemedWindowClass:delete()
   local id = self.id
   if self.window_map[id] ~= self or self._delete_pending then return end
   if WindowDelete(id) ~= error_code.eItemInUse then return end

   -- A hotspot callback must return before MUSHclient can delete its window.
   self._delete_pending = true
   coroutine.wrap(function()
      require("wait").time(0.1)
      if self.window_map[id] ~= self then return end
      local status = WindowDelete(id)
      self._delete_pending = nil
      check(status)
   end)()
end

function ThemedWindowClass:_delete(previous, ...)
   local id = self.id
   if not self._delete_pending then
      if self.do_on_delete then self:do_on_delete() end
      self:_save_configuration()
   end
   local status = previous(...)
   if status == error_code.eItemInUse then return status end
   self.window_map[id] = nil
   self:_release_window()
   return status
end

callback_proxy.wrap("WindowDelete", function(previous, win, ...)
   local id = win
   if type(win) == "userdata" then
      if win:GetWorldID() ~= GetWorldID() then return previous(win, ...) end
      id = ...
   end
   local window = ThemedWindowClass.window_map[tostring(id)]
   if window then return window:_delete(previous, win, ...) end
   return previous(win, ...)
end, world)

function ThemedWindowClass:clear()
   self:_blank_body()
end

-- Keep blank() for compatibility with existing plugins.
ThemedWindowClass.blank = ThemedWindowClass.clear

function ThemedWindowClass:_blank_body(keep_bar)
   for id in pairs(self.body_buttons) do
      self:remove_button(id)
   end
   local ButtonBar = package.loaded.button_bar
   if ButtonBar then ButtonBar._disable_in_body(self, keep_bar) end
   WindowRectOp(self.id, 2, self.bodyleft, self.bodytop, self.bodyright+1, self.bodybottom+1, Theme.PRIMARY_BODY)
end

function ThemedWindowClass:draw()
   local draw_body = self._draw_body or self.draw_body
   if draw_body then draw_body(self) end
   self:dress_window()
   BufferedRepaint()
end

function ThemedWindowClass:_release_window()
   if self.help_win then
      WindowDelete(self.help_win)
      self.help_win = nil
   end
   for id, window in pairs(self.hotspot_map) do
      if window == self then self.hotspot_map[id] = nil end
   end
   if self._release_contents then self:_release_contents() end
   self.id = nil
end

function ThemedWindowClass:_update_body_metrics()
   self.bodyleft, self.bodytop, self.bodyright, self.bodybottom = Theme.BodyMetrics(
      self.id, self.title_font, WindowFontInfo(self.id, self.title_font, 1), not self.title_hidden and self.title and #self.title or 0)
end

function ThemedWindowClass:_redraw(theme_changed)
   if theme_changed and self.raw_title then
      self.title = ToMultilineStyles(self.raw_title, Theme.THREE_D_SURFACE_DETAIL, nil, true, true)
   end
   self:_update_body_metrics()
   ThemedWindowClass.draw(self)
end

function ThemedWindowClass.DeleteCallback(flags, hotspot_id)
   if bit.band(flags, miniwin.hotspot_got_lh_mouse) == 0 then
      return  -- ignore non-left mouse button
   end
   if ThemedWindowClass.hotspot_map[hotspot_id] then
      ThemedWindowClass.hotspot_map[hotspot_id]:delete()
   end
end

local function window_for_resize(flags, hotspot_id)
   local window = ThemedWindowClass.hotspot_map[hotspot_id]
   if bit.band(flags, window.resize_buttons) ~= 0 then return window end
end

function ThemedWindowClass.ResizeMouseDownCallback(flags, hotspot_id)
   local window = window_for_resize(flags, hotspot_id)
   if not window then return end
   window.resize_startx, window.resize_starty = window_snap.mouse_down_position(window.id)
   window.resize_snap = window_snap.begin_resize(window.id)
end

function ThemedWindowClass.ResizeMoveCallback(flags, hotspot_id)
   if GetPluginVariable("c293f9e7f04dde889f65cb90", "lock_down_miniwindows") == "1" then
      return
   end
   local window = window_for_resize(flags, hotspot_id)
   if not window then return end

   local posx, posy = WindowInfo(window.id, 17), WindowInfo(window.id, 18)
   if window.resize_snap then
      local selection
      posx, posy, selection = window_snap.resize_coordinates(
         window.resize_snap, posx, posy, nil, nil,
         window.windowinfo and window.windowinfo.window_friends)
      window_snap.show_feedback(selection)
   end
   local redraw = utils.timer() - window.last_resize_draw > 0.0333
   window:_resize_move(posx, posy, redraw)
   if redraw then window.last_resize_draw = utils.timer() end
end

function ThemedWindowClass:_resize_move(posx, posy, redraw)
   local left, top = WindowInfo(self.id, 10), WindowInfo(self.id, 11)
   local width = self.width + posx - self.resize_startx
   local height = self.height + posy - self.resize_starty
   if width < self.min_drag_width then
      width = self.min_drag_width
      posx = left + width
   elseif left + width > GetInfo(281) then
      width = GetInfo(281) - left
      posx = left + width
   end
   if height < self.min_drag_height then
      height = self.min_drag_height
      posy = top + height
   elseif top + height > GetInfo(280) then
      height = GetInfo(280) - top
      posy = top + height
   end
   if self._drag_height then
      local fitted = self:_drag_height(width, height, GetInfo(280) - top)
      if not fitted then return end
      if fitted ~= height then height, posy = fitted, top + fitted end
   end
   self.width, self.height = width, height
   self.resize_startx, self.resize_starty = posx, posy
   if redraw then
      self:resize(self.width, self.height, true)
      BufferedRepaint()
   end
end

function ThemedWindowClass.ResizeReleaseCallback(flags, hotspot_id)
   local window = window_for_resize(flags, hotspot_id)
   if not window then return end
   if window.resize_snap then
      window_snap.finish_feedback()
      window.resize_snap = nil
   end
   window:_resize_release()
   window:save_geometry()
end

function ThemedWindowClass:_resize_release()
   self:resize(self.width, self.height, false)
   BufferedRepaint()
end

function ThemedWindowClass:resize(width, height, still_dragging, min_width, min_height)
   self.width = width or self.width
   self.height = height or self.height

   if min_width then
      self.width = math.max(self.width, min_width)
   end
   if min_height then
      self.height = math.max(self.height, min_height)
   end

   SetBufferedRepaintPaused(true)
   local ok, failure = pcall(function()
      check(WindowResize(self.id, self.width, self.height, Theme.PRIMARY_BODY))
      self:_update_body_metrics()
      local draw_body
      if still_dragging then
         draw_body = self._draw_body_while_resizing or self.draw_body_while_resizing
      else
         draw_body = self._draw_body or self.draw_body
      end
      if draw_body then draw_body(self) else self:clear() end
      self:dress_window()
   end)
   SetBufferedRepaintPaused(false)
   if not ok then
      self.width, self.height = WindowInfo(self.id, 3), WindowInfo(self.id, 4)
      error(failure, 0)
   end
end

function ThemedWindowClass:add_button(id, left, top, text, utf8, tooltip, mousedown_callback, mouseup_callback,
      font, x_padding, y_padding, width, height, style, selection_mode)
   local right, bottom = Theme.AddButton(self.id, id, font or self.title_font, left or self.bodyleft, top or self.bodytop,
      text, utf8, x_padding, y_padding, tooltip, mousedown_callback, mouseup_callback, width, height, style, selection_mode)
   self.hotspot_map[id] = self
   self.body_buttons[id] = bottom > self.bodytop or nil
   return right, bottom
end

function ThemedWindowClass:remove_button(id)
   if self.hotspot_map[id] ~= self or not Theme.button_metrics[id] then return end
   WindowDeleteHotspot(self.id, id)
   self.body_buttons[id] = nil
   self.hotspot_map[id] = nil
   Theme.button_metrics[id] = nil
   Theme.button_callbacks[id] = nil
end

-- deprecated
function ThemedWindowClass:add_3d_text_button(id, left, top, text, utf8, tooltip, mousedown_callback, mouseup_callback,
      font, x_padding, y_padding, width, height, selection_mode)
   return self:add_button(id, left, top, text, utf8, tooltip, mousedown_callback, mouseup_callback,
      font, x_padding, y_padding, width, height, Theme.STYLE_3D, selection_mode)
end


function ThemedWindowClass.ShowHelpCallback(flags, hotspot)
   local window = ThemedWindowClass.hotspot_map[hotspot]
   window:_show_help(hotspot)
end

function ThemedWindowClass.HideHelpCallback(flags, hotspot)
   ThemedWindowClass.hotspot_map[hotspot]:_hide_help()
end

function ThemedWindowClass.HelpClickCallback(flags, hotspot)
   if bit.band(flags, miniwin.hotspot_got_lh_mouse) ~= 0 then
      ThemedWindowClass.hotspot_map[hotspot]:on_help_click()
   end
end

function ThemedWindowClass:_show_help(hotspot)
   if not self.help_win then
      local id
      repeat id = self.id .. "_help_" .. GetUniqueID() until not WindowInfo(id, 1)
      check(WindowCreate(id, 0, 0, 1, 1, miniwin.pos_top_left, miniwin.create_absolute_location, Theme.SECONDARY_BODY))
      self.help_win = id
      require("miniwindow_z_order").set(id, "top")
   end
   check(WindowFont(self.help_win, self.title_font, self.title_font_name, self.title_font_size, false, false, false, false, 0))
   local window_left = WindowInfo(self.id, 10)
   local window_top = WindowInfo(self.id, 11)
   local cursor_gap = 32
   local left = window_left + WindowHotspotInfo(self.id, hotspot, 1) - cursor_gap
   local right = window_left + WindowHotspotInfo(self.id, hotspot, 3) + cursor_gap
   local above = window_top + WindowHotspotInfo(self.id, hotspot, 2) - cursor_gap
   local below = window_top + WindowHotspotInfo(self.id, hotspot, 4) + cursor_gap
   Theme.Popup(self.help_win, self.title_font, self.help_mouseover_lines, left - 1, window_top, left, right, above, below)
end

function ThemedWindowClass:_hide_help()
   if self.help_win then WindowShow(self.help_win, false) end
end

function ThemedWindowClass:_draw_help()
   local hotspot = "<help>" .. self.id
   local mouseover = self.help_mouseover_lines and #self.help_mouseover_lines > 0
   if self.title_hidden or not self.title or not (mouseover or self.on_help_click) then
      if self.hotspot_map[hotspot] then
         self:_hide_help()
         WindowDeleteHotspot(self.id, hotspot)
         self.hotspot_map[hotspot] = nil
      end
      return
   end
   local font = self.title_font
   local height = WindowFontInfo(self.id, font, 1)
   local x = self.width - WindowTextWidth(self.id, font, "?") - 6
   local y = math.max(2, (self.bodytop - height) / 2)
   local right = Theme.DrawTextBox(self.id, font, x - 1, y - 2, "?", false, false)
   if WindowMoveHotspot(self.id, hotspot, x - 3, y - 4, right + 4, y + height) ~= 0 then
      self.hotspot_map[hotspot] = self
      check(WindowAddHotspot(self.id, hotspot, x - 3, y - 4, right + 4, y + height,
         mouseover and "ThemedWindowClass.ShowHelpCallback" or "",
         mouseover and "ThemedWindowClass.HideHelpCallback" or "", "", "",
         self.on_help_click and "ThemedWindowClass.HelpClickCallback" or "", "", miniwin.cursor_help, 0))
   end
end

function ThemedWindowClass:dress_window(new_title)
   if new_title then
      self.raw_title = new_title
      self.title = ToMultilineStyles(new_title, Theme.THREE_D_SURFACE_DETAIL, nil, true, true)
   end

   local title = not self.title_hidden and self.title
   local show_close = self.is_closeable and title and #title > 0
   local boxwidth = 0
   if show_close then
      boxwidth = WindowTextWidth(self.id, self.title_font, "!") + (3*Theme.TITLE_PADDING) + 5
   end
   self:draw_frame(title, self.title_alignment, boxwidth)

   if WindowMoveHotspot(self.id, "zzzzzzzzzz"..self.id.."_body", self.bodyleft, self.bodytop, self.bodyright, self.bodybottom) ~= 0 then
      local cursor = 0
      if not title or #title == 0 then
         cursor = 1
      end
      self.hotspot_map["zzzzzzzzzz"..self.id.."_body"] = self
      WindowAddHotspot(self.id, "zzzzzzzzzz"..self.id.."_body", self.bodyleft, self.bodytop, self.bodyright, self.bodybottom, nil, nil, nil, nil, "ThemedWindowClass.RightClickMenuCallback", "", cursor, 0)
   end

   local close_id = self.id .. "_close"
   if show_close then
      local close_tip = self.close_button_tooltip or "Remove Window"
      local close_height = Theme.TextHeight(self.id, self.title_font) + 2 * Theme.TITLE_PADDING + 2
      local right, bottom = self:add_3d_text_button(close_id, -1, -1, "!", false, close_tip,
         ThemedWindowClass.LeftButtonOnlyCallback, ThemedWindowClass.DeleteCallback,
         self.title_font, Theme.TITLE_PADDING, Theme.TITLE_PADDING, nil, close_height)
      right = right+1
      WindowLine(self.id, right, -1, right, bottom, Theme.THREE_D_HIGHLIGHT, miniwin.pen_solid, 1)
   else
      self:remove_button(close_id)
   end

   if self.help_mouseover_lines or self.on_help_click then self:_draw_help() end
   if self.do_after_dressing then self:do_after_dressing() end
end

function ThemedWindowClass:set_menu_extension(callback)
   self.menu_extension = callback
end

function ThemedWindowClass:_build_menu(add_window_items)
   local menu_strings, menu_functions = {}, {}
   local function add_items(items)
      for _, item in ipairs(items) do
         table.insert(menu_strings, item[1])
         if type(item[2]) == "function" then
            table.insert(menu_functions, item[2])
         end
      end
   end

   local window_items, player_items, file_items, tab_items
   if self.menu_extension then
      window_items, player_items, file_items, tab_items = self:menu_extension()
   end
   if add_window_items then
      add_window_items(self, add_items, window_items, file_items, tab_items)
   elseif window_items then
      add_items(window_items)
   end

   if #menu_strings > 0 then table.insert(menu_strings, "-") end
   table.insert(menu_strings, table.concat(self.menu_table, "|"))
   for _, handler in ipairs(self.menu_handlers) do table.insert(menu_functions, handler) end
   if player_items and #player_items > 0 then
      table.insert(menu_strings, "-")
      add_items(player_items)
   end
   return table.concat(menu_strings, "|"), menu_functions
end

function ThemedWindowClass:get_menu_items()
   if not self.menu_extension then return table.concat(self.menu_table, "|"), self.menu_handlers end
   return self:_build_menu()
end

function ThemedWindowClass:right_click_menu(hotspot_id)
   local menu_string, menu_handlers = self:get_menu_items()

   if menu_string:sub(1,1) ~= "!" then
      menu_string = "!"..menu_string
   end

   local result = tonumber(WindowMenu(
      self.id,
      WindowInfo(self.id, 14), -- x coord
      WindowInfo(self.id, 15), -- y coord
      menu_string
   ))
   if result then
      menu_handlers[result]()
   end
end


function ThemedWindowClass:_set_title_font(name, size)
   self.title_font_name = name or "Dina"
   self.title_font_size = size or 10
   if self.title_font_name == "Dina" and not utils.getfontfamilies().Dina then
      AddFont(GetInfo(66) .. "\\Dina.fon")
   end
   WindowFont(self.id, self.title_font, self.title_font_name, self.title_font_size, false, false, false, false, 0)
   self:_update_body_metrics()
end

function ThemedWindowClass:_initialize(options)
   self.raw_title = options.title
   self.title_alignment = options.title_alignment
   self.is_closeable = options.is_closeable
   if self.is_closeable == nil then self.is_closeable = options.is_temporary end
   self.create_flags = options.body_is_transparent and miniwin.create_transparent or 0
   self.close_button_tooltip = options.close_button_tooltip
   self.drag_cursor = options.drag_cursor
   self.drag_tooltip = options.drag_tooltip
   self.help_mouseover_lines = options.help_mouseover_lines
   self.on_help_click = options.on_help_click

   self.menu_table = {"Bring To Front", "Send To Back"}
   self.menu_handlers = {
      function() self:bring_to_front() end,
      function() self:send_to_back() end
   }
   if self.raw_title then
      self.title = ToMultilineStyles(self.raw_title, Theme.THREE_D_SURFACE_DETAIL, nil, true, true)
      self.title_hidden = GetVariable("themed_miniwindow_title_hidden"..self.id) == "1"
      table.insert(self.menu_table, "Show/Hide Titlebar")
      table.insert(self.menu_handlers, function()
         self.title_hidden = not self.title_hidden
         self:_save_window_setting("title_hidden", self.title_hidden and 1 or 0)
         if self.title_hidden then
            WindowRectOp(self.id, 2, 0, 0, self.width, self.bodytop, Theme.PRIMARY_BODY)
         end
         self:_redraw(false)
      end)
   end

   check(self:create_window(Theme.PRIMARY_BODY, miniwin.create_absolute_location + self.create_flags, options.drag_area_handlers))
   if self._initialize_contents then
      self:_initialize_contents(options)
   else
      self.draw_body_while_resizing = options.draw_body_while_resizing or options.do_while_resizing
      self.draw_body = options.draw_body or options.do_after_resizing
      self:_set_title_font(options.title_font_name, options.title_font_size)
   end
   self.do_after_dressing = options.do_after_dressing
   self:dress_window()
   if not options.defer_showing then WindowShow(self.id, true) end
end

function ThemedWindowClass:_new(options, resizer_type)
   local id = options.id
   assert(type(id) == "string" and id ~= "", "A themed window needs a non-empty string ID")
   assert(options.default_left_position, "default_left_position is required")
   assert(options.default_top_position, "default_top_position is required")
   assert(options.default_width, "default_width is required")
   assert(options.default_height, "default_height is required")
   if ThemedWindowClass.window_map[id] then
      -- The old window must be gone before the constructor reuses its ID.
      local status = WindowDelete(id)
      if status == error_code.eItemInUse then check(status) end
   end
   local instance = setmetatable({
      id = id,
      default_left_position = options.default_left_position,
      default_top_position = options.default_top_position,
      default_width = options.default_width,
      default_height = options.default_height,
      resizer_type = resizer_type,
      body_buttons = {},
      right_click_menu = options.right_click_menu,
      do_on_delete = options.on_delete,
   }, self)
   local ok, failure = pcall(instance._initialize, instance, options)
   if not ok then
      if WindowInfo(id, 23) == GetPluginID() then WindowDelete(id) end
      instance:_release_window()
      error(failure, 0)
   end
   self.window_map[id] = instance
   return instance
end

local function ThemedBasicWindow(
   id, default_left_position, default_top_position, default_width, default_height, title, title_alignment, is_closeable,
   resizer_type, draw_body_while_resizing, draw_body, on_delete, title_font_name, title_font_size, defer_showing,
   body_is_transparent, close_button_tooltip, do_after_dressing, right_click_menu, help_mouseover_lines, on_help_click,
   drag_cursor, drag_tooltip, drag_area_handlers
)
   local options = id
   if type(id) ~= "table" then
      options = {
         id = id, default_left_position = default_left_position, default_top_position = default_top_position,
         default_width = default_width, default_height = default_height, title = title, title_alignment = title_alignment,
         is_closeable = is_closeable, resizer_type = resizer_type, draw_body_while_resizing = draw_body_while_resizing,
         draw_body = draw_body, on_delete = on_delete, title_font_name = title_font_name,
         title_font_size = title_font_size, defer_showing = defer_showing, body_is_transparent = body_is_transparent,
         close_button_tooltip = close_button_tooltip, do_after_dressing = do_after_dressing,
         right_click_menu = right_click_menu, help_mouseover_lines = help_mouseover_lines, on_help_click = on_help_click,
         drag_cursor = drag_cursor, drag_tooltip = drag_tooltip, drag_area_handlers = drag_area_handlers,
      }
      -- Earlier positional calls passed window_options here.
      if type(do_after_dressing) == "table" then
         options.do_after_dressing = nil
         for key, value in pairs(do_after_dressing) do options[key] = value end
      end
   end
   return ThemedWindowClass:_new(options, options.resizer_type)
end

-- Register at script load so MUSHclient also sees callbacks for windows created later.
callback_proxy.wrap("OnPluginSaveState", function(previous, ...)
   for _, window in pairs(ThemedWindowClass.window_map) do window:_save_configuration() end
   if previous then return previous(...) end
end)

callback_proxy.wrap("OnPluginClose", function(previous, ...)
   if previous then previous(...) end
   for _, window in pairs(ThemedWindowClass.window_map) do window:delete() end
end)

callback_proxy.wrap("OnPluginDisable", function(previous, ...)
   for _, window in pairs(ThemedWindowClass.window_map) do
      if window.visible_before_disable == nil then
         window.visible_before_disable = WindowInfo(window.id, 5)
      end
   end
   if previous then previous(...) end
   for _, window in pairs(ThemedWindowClass.window_map) do window:hide() end
end)

-- Layout restore can move or resize a window while its plugin is disabled.
function ThemedWindowClass:_sync_geometry()
   local width, height = WindowInfo(self.id, 3), WindowInfo(self.id, 4)
   self:_save_position()
   if width == self.width and height == self.height then return false end
   self.width, self.height = width, height
   return true
end

callback_proxy.wrap("OnPluginEnable", function(previous, ...)
   for _, window in pairs(ThemedWindowClass.window_map) do
      if window:_sync_geometry() then window:_redraw(false) end
      if window.visible_before_disable then window:show() end
      window.visible_before_disable = nil
   end
   if previous then return previous(...) end
end)

function ThemedWindowClass._redraw_windows(theme_changed)
   for _, window in pairs(ThemedWindowClass.window_map) do
      window:_sync_geometry()
      window:_redraw(theme_changed)
   end
end

callback_proxy.wrap("OnPluginRedraw", function(previous, ...)
   ThemedWindowClass._redraw_windows(false)
   if previous then previous(...) end
end)

-- Apply plugin theme settings before any window redraws, including on a direct theme load.
callback_proxy.wrap("load_theme", function(load, ...)
   load(...)
   ThemedWindowClass._redraw_windows(true)
end, Theme)

callback_proxy.wrap("OnPluginThemeChange", function(previous, ...)
   Theme.reload_theme()
   if previous then previous(...) end
end)

return ThemedBasicWindow
