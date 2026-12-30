require "themed_basic_window"
require "text_rect"
local ButtonBar = require "button_bar"
local copytable = require "copytable"
local serialize = require "serialize"

ThemedTextWindowClass = setmetatable({}, ThemedWindowClass)
ThemedTextWindowClass.__index = ThemedWindowClass.__index
ThemedTextWindowClass.__newindex = ThemedWindowClass.__newindex

local unshared_activity = ""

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

function ThemedTextWindowClass:_clear_tab_activity(tab, recipient)
   if recipient then
      for group in pairs(tab.unread) do
         if group:find(recipient, 1, true) then tab.unread[group] = nil end
      end
      if next(tab.unread) then return end
   end
   tab.unread = nil
   self.button_bar:set_highlight(tab.id, false)
end

function ThemedTextWindowClass:_forget_unread_recipient(position, removed)
   -- Saved groups also use tab positions. Remove an erased tab and shift positions after a deletion.
   for _, tab in ipairs(self.tabs) do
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

function ThemedTextWindowClass:_append_message(tab, multiline_styles, links, group, active, shown_in_active_tab)
   tab.rect:addText(multiline_styles, links)
   if tab ~= active and (not shown_in_active_tab or self.highlight_mode == 0) then
      if tab.unread then
         tab.unread[group] = true
      else
         tab.unread = {[group] = true}
         self.button_bar:set_highlight(tab.id, true)
         return true
      end
   end
   return false
end

function ThemedTextWindowClass:_has_tab_bar()
   return #self.tabs > 1
end

function ThemedTextWindowClass:_tab_body_height()
   local rect = self.textrect
   local controls = self.resizer_type and Theme.RESIZER_SIZE or 0
   if rect.scrollbar then
      controls = controls + 2 * Theme.RESIZER_SIZE + rect.scrollbar.min_thumb_size
   end
   return math.max(rect.line_height + 2 * rect.padding, controls)
end

function ThemedTextWindowClass:_drag_height(width, height, limit)
   if not self:_has_tab_bar() then return height end
   local interior = width - (WindowInfo(self.id, 3) - self.bodyright + self.bodyleft - 1)
   if interior < self.button_bar:minimum_width() then return end
   local current = WindowInfo(self.id, 4)
   local frame = current - self.bodybottom + self.bodytop
   local required = frame + self:_tab_body_height() + self.button_bar:height(interior)
   -- A narrower bar can wrap onto another row. Reject the drag if that row cannot fit.
   if required > math.min(limit, math.max(current, height)) then return end
   return math.max(height, required)
end

function ThemedTextWindowClass:_create_button_bar()
   local options = self.options
   local bar = ButtonBar.new(self.id, self.title_font, Theme.BUTTON_SELECT_TOGGLE, true, options.button_style,
      function(_, _, position) self:select_tab(position) end,
      function(_, position)
         if position ~= self.current_tab then self:select_tab(position) end
         self.textrect:rightClickMenu()
      end, nil, nil, nil, nil,
      options.horizontal_gap, options.vertical_gap, options.fill_width, options.columnar, options.column_width)
   for _, edge in ipairs({"left", "right", "top", "bottom"}) do
      bar:set_margin(edge, options[edge .. "_margin"])
   end
   return bar
end

function ThemedTextWindowClass:_make_rect(tab, top, right, bottom)
   local options = self.options
   local rect = TextRect.new(
      self.id, "tr"..tab.id, self.bodyleft, top or self.text_top or self.bodytop, right or self.bodyright,
      (bottom or self.bodybottom) - 1,
      options.text_max_lines, options.text_scrollable, Theme.PRIMARY_BODY, options.text_padding,
      self.font_name, self.font_size, nil, nil, not options.text_selectable, not options.add_copy_right_click_options,
      not options.url_hyperlinks, not options.autowrap,
      function() return self:get_menu_items() end, self.line_spacing,
      options.right_click_menu and function(hotspot_id) return self:right_click_menu(hotspot_id) end,
      options.text_scrollable, self.resizer_type and Theme.RESIZER_SIZE
   )
   tab.rect = rect
   rect.show_scrollback_marker = options.show_scrollback_marker ~= false
   rect:set_selection_callback(options.text_selection_callback)
   if options.column_guide then rect:set_column_guide(options.column_guide) end
end

function ThemedTextWindowClass:_activate_tab(position)
   self.current_tab = position
   self.textrect = self.tabs[position].rect
   self.scrollbar = self.textrect.scrollbar
end

function ThemedTextWindowClass:_release_tabs(tabs, bar)
   if bar then
      bar:destroy()
      bar.win = nil
   end
   for _, tab in ipairs(tabs or {}) do
      if tab.rect then tab.rect:destroy() end
   end
end

function ThemedTextWindowClass:_release_contents()
   self:_release_tabs(self.tabs, self.button_bar)
   self.scrollbar = nil
end

function ThemedTextWindowClass:_set_font(name, size)
   self.font_changed = true
   self.font_name, self.font_size = name, size
   if self.options.use_text_font_for_title then self:_set_title_font(name, size) end
   for _, tab in ipairs(self.tabs) do
      tab.rect:loadFont(name, size)
      tab.rect:reWrapLines()
   end
end

function ThemedTextWindowClass:reset()
   if self.font_name ~= self.default_font_name or self.font_size ~= self.default_font_size then
      self:_set_font(self.default_font_name, self.default_font_size)
   end
   ThemedWindowClass.reset(self)
end

-- Measure the final text area before wrapping saved lines or resizing the live window.
function ThemedTextWindowClass:_tab_bounds(bar)
   if not bar then return self.bodytop, self.bodyright, self.bodybottom end
   local width = math.max(self.bodyright - self.bodyleft + 1, bar:minimum_width())
   local top = self.bodytop + bar:height(width)
   return top, self.bodyleft + width - 1, math.max(self.bodybottom, top + self:_tab_body_height())
end

function ThemedTextWindowClass:_layout_tabs(dragging)
   local bar = self:_has_tab_bar() and self.button_bar
   local top, right, bottom = self:_tab_bounds(bar)
   local grew = false
   if bar then
      local extra_height = bottom - self.bodybottom
      if right > self.bodyright or extra_height > 0 then
         local height = self.height + extra_height
         local new_width = self.width + right - self.bodyright
         check(WindowResize(self.id, new_width, height, Theme.PRIMARY_BODY))
         self.width, self.height = new_width, height
         self:_update_body_metrics()
         grew = true
         if extra_height > 0 then
            local client_height = GetInfo(280)
            local top = math.max(0, client_height - height)
            if client_height > 0 and bit.test(WindowInfo(self.id, 8), miniwin.create_absolute_location)
               and WindowInfo(self.id, 2) > top then
               check(WindowPosition(self.id, WindowInfo(self.id, 1), top, WindowInfo(self.id, 7), WindowInfo(self.id, 8)))
            end
         end
      end
      assert(bar:set_bounds(self.bodyleft, self.bodytop, self.bodyright), "Could not fit the tab buttons")
   end
   -- A plugin can reserve part of the text area, as the Input Bar does for its grip.
   if self.text_top == top and self.text_right == self.bodyright and self.text_bottom == self.bodybottom
      and not self.rewrap_pending then
      return grew
   end
   local rewrap = self.rewrap_pending or self.text_right ~= self.bodyright
   self.rewrap_pending = dragging and rewrap
   self.text_top, self.text_right, self.text_bottom = top, self.bodyright, self.bodybottom
   for _, tab in ipairs(self.tabs) do
      local rect = tab.rect
      local at_end = rect.end_line == rect.num_wrapped_lines
      local old_top = rect.top
      rect:setRect(self.bodyleft, top, self.bodyright, self.bodybottom - 1)
      if not dragging and rewrap and rect.num_raw_lines > 0 then
         rect:reWrapLines()
         if at_end then rect:setScroll(rect.num_wrapped_lines, true) end
      elseif top ~= old_top then
         rect:setScroll(at_end and rect.num_wrapped_lines or rect:getScroll(), true)
      end
   end
   return grew
end

function ThemedTextWindowClass:blank()
   error("ThemedTextWindow does not support blank(). Use clear() to clear the current tab.", 2)
end

function ThemedTextWindowClass:_draw_contents()
   if self:_has_tab_bar() then self.button_bar:draw() end
   self.textrect:draw()
end

function ThemedTextWindowClass:_draw_body_while_resizing()
   self:_blank_body(self.button_bar)
   self:_layout_tabs(true)
   self:_draw_contents()
end

function ThemedTextWindowClass:_draw_body()
   self:_blank_body(self.button_bar)
   self:_layout_tabs(false)
   self:_draw_contents()
end

function ThemedTextWindowClass:_redraw(theme_changed)
   if theme_changed then
      for _, tab in ipairs(self.tabs) do
         local rect = tab.rect
         rect:set_bgcolor(Theme.PRIMARY_BODY)
         if rect.scrollbar and rect.scrollbar.width ~= Theme.RESIZER_SIZE - 1 then
            rect.scrollbar_bottom_margin = self.resizer_type and Theme.RESIZER_SIZE or 0
            self.text_right = nil -- Rewrap even when the outer window has not changed size.
         end
      end
   end
   ThemedWindowClass._redraw(self, theme_changed)
end

function ThemedTextWindowClass:_finish_draw(grew)
   -- Without a scrollbar, the text can cover the resize handle.
   if grew or (self.resizer_type and not self.scrollbar) then
      self:dress_window()
   end
   BufferedRepaint()
end

function ThemedTextWindowClass:_draw_text()
   self.textrect:draw()
   self:_finish_draw()
end

function ThemedTextWindowClass:draw()
   local grew = self:_layout_tabs(false)
   self:_draw_contents()
   self:_finish_draw(grew)
end

function ThemedTextWindowClass:add_text(styles_or_color_coded_text, draw_after, hyperlinks)
   self.textrect:addText(styles_or_color_coded_text, hyperlinks)
   if draw_after ~= false and WindowInfo(self.id, 5) then
      self:_draw_text()
   end
end

-- deprecated. use add_text instead
function ThemedTextWindowClass:add_color_line(color_text)
   self:add_text(color_text)
end

-- deprecated. use add_text instead
function ThemedTextWindowClass:add_styles(styles)
   self:add_text(styles)
end

function ThemedTextWindowClass:_clear_tab(position, draw_after)
   local tab = self.tabs[position]
   if tab then
      tab.rect:clear(false)
      self:_clear_tab_activity(tab)
      self:_forget_unread_recipient(position, false)
      if draw_after then self:draw() end
   else
      ColourNote("white", "red", "Tab not found.")
      BufferedRepaint()
   end
end

function ThemedTextWindowClass:clear(draw_after)
   self:_clear_tab(self.current_tab, draw_after ~= false and WindowInfo(self.id, 5))
end

function ThemedTextWindowClass:clear_tab(position)
   if position == nil then
      position = self.current_tab
   elseif type(position) == "string" then
      position = self:find_tab(position)
   end
   self:_clear_tab(position, true)
end

function ThemedTextWindowClass:_new_tab(bar, id, name, utf8)
   if name == "" then name, utf8 = nil, false end
   bar:add(id, name, utf8)
   return {id = id, name = name, utf8 = utf8}
end

function ThemedTextWindowClass:_append_tab(name, utf8)
   local tab = self:_new_tab(self.button_bar, self.last_tab_id + 1, name, utf8)
   self.tabs[#self.tabs + 1] = tab
   self.last_tab_id = tab.id
   self:_make_rect(tab)
   return tab
end

function ThemedTextWindowClass:add_tab(name, utf8, activity)
   local tab = self:_append_tab(name, utf8)
   self.tabs_configured = true
   if activity then
      tab.unread = {[unshared_activity] = true}
      self.button_bar:set_highlight(tab.id, true)
   end
   self:draw()
   return #self.tabs
end

function ThemedTextWindowClass:rename_tab(position, name, utf8)
   if position >= 1 and position <= #self.tabs then
      local tab = self.tabs[position]
      name = Trim(name or "")
      if name == "" then name, utf8 = nil, false end
      self.button_bar:rename(tab.id, name, utf8)
      tab.name, tab.utf8 = name, utf8
      self.tabs_configured = true
      self:draw()
      return position
   end
end

function ThemedTextWindowClass:remove_tab(position)
   assert(#self.tabs > 1, "The window needs at least one tab")
   position = position or self.current_tab
   local tab = assert(self.tabs[position], "Invalid tab")
   local current_tab = self.current_tab
   tab.rect:destroy()
   self.button_bar:remove(tab.id)
   table.remove(self.tabs, position)
   self:_forget_unread_recipient(position, true)
   if not self:_has_tab_bar() then self.button_bar:disable() end
   if position == current_tab then
      self.textrect = nil
      self:select_tab(position)
   else
      self.current_tab = position < current_tab and current_tab - 1 or current_tab
      self:draw()
      Repaint()
   end
end

function ThemedTextWindowClass:find_tab(name_or_number)
   local query = tostring(name_or_number)
   local upper_query = query:upper()
   for i, tab in ipairs(self.tabs) do
      local name = tab.name
      if name and name:upper() == upper_query then return i end
   end

   -- A numeric tab name takes precedence over a position.
   local position = tonumber(query)
   if position and position >= 1 and position <= #self.tabs
      and position == math.floor(position) and tostring(position) == query then
      return position
   end
end

function ThemedTextWindowClass:get_tab_name(position)
   local tab = self.tabs[position or self.current_tab]
   if not tab then return nil end
   return tab.name, tab.utf8 == true
end

function ThemedTextWindowClass:select_tab(position)
   if type(position) == "string" then position = self:find_tab(position) end
   if type(position) ~= "number" then return end
   assert(position % 1 == 0, "A tab position must be an integer")
   position = math.min(math.max(position, 1), #self.tabs)
   if self.textrect then self.textrect:unInit() end
   self:_activate_tab(position)
   local tab = self.tabs[position]
   self:_clear_tab_activity(tab)
   if self.highlight_mode == 2 then
      local recipient = "," .. position .. ","
      for _, other in ipairs(self.tabs) do
         if other.unread then self:_clear_tab_activity(other, recipient) end
      end
   end
   self.button_bar:select(tab.id)
   self:draw()
   Repaint()
   return position
end

function ThemedTextWindowClass:next_tab()
   self:select_tab(self.current_tab % #self.tabs + 1)
end

function ThemedTextWindowClass:previous_tab()
   self:select_tab((self.current_tab - 2) % #self.tabs + 1)
end

function ThemedTextWindowClass:scroll_to_end()
   self.textrect:setScroll(self.textrect.num_wrapped_lines, true)
   self:_draw_text()
end

function ThemedTextWindowClass:get_styles()
   return self.textrect:getStyles()
end

function ThemedTextWindowClass:get_text()
   return self.textrect:getText()
end

function ThemedTextWindowClass:text_width(styles_or_color_coded_text)
   return self.textrect:textWidth(styles_or_color_coded_text)
end

function ThemedTextWindowClass:set_scroll(pos)
   self.textrect:setScroll(pos)
end

function ThemedTextWindowClass:set_line_spacing(spacing)
   self.line_spacing = spacing
   for _, tab in ipairs(self.tabs) do
      tab.rect:setLineSpacing(spacing)
   end
   self:_save_window_setting("line_spacing", spacing or 0)
   self:draw()
end

function ThemedTextWindowClass:add_text_to_tabs(multiline_styles, positions, links, mark_read_across_tabs)
   local shown_in_active_tab = false
   for _, position in ipairs(positions) do
      if position == self.current_tab then
         shown_in_active_tab = true
         break
      end
   end

   local group = unshared_activity
   if mark_read_across_tabs ~= false and #positions > 1 and (not shown_in_active_tab or self.highlight_mode == 0) then
      local recipients = {}
      for _, position in ipairs(positions) do
         if self.tabs[position] then recipients[#recipients + 1] = position end
      end
      group = unread_group(recipients)
   end
   local redraw = false
   local active = self.tabs[self.current_tab]
   for _, position in ipairs(positions) do
      local tab = self.tabs[position]
      if tab and self:_append_message(tab, multiline_styles, links, group, active, shown_in_active_tab) then
         redraw = true
      end
   end
   if redraw then
      self:draw()
   elseif shown_in_active_tab then
      self:_draw_text()
   end
end

function ThemedTextWindowClass:fit_size(content_width, num_content_lines, max_width, max_height)
   local height = nil
   local width = nil
   if content_width then
      width = content_width
      if self.scrollbar then
         width = width + Theme.RESIZER_SIZE
      end
      width = width + (self.textrect.padding * 2) + (self.bodyleft * 2) + 1
   end
   if width and max_width then
      width = math.min(max_width, width)
   end
   local top = self.bodytop
   if self:_has_tab_bar() then
      local interior = self.bodyright - self.bodyleft + 1 + (width or self.width) - self.width
      top = top + self.button_bar:height(math.max(interior, self.button_bar:minimum_width()))
   end
   if num_content_lines then
      height = (self.textrect.line_height * num_content_lines) + (self.textrect.padding*3) + top
   end
   if height and max_height then
      height = math.min(max_height, height)
   end

   local min_width = WindowTextWidth(self.id, self.title_font, "W") + (self.textrect.padding * 2) + (self.bodyleft * 2) + 2
   local min_height = self.textrect.line_height + (self.textrect.padding*2) + top + 2

   self:resize(width, height, false, min_width, min_height)
end

function ThemedTextWindowClass:fit_contents(max_width, max_height)
   local width = 0
   for _, styles in ipairs(self:get_styles()) do
      width = math.max(width, self:text_width(styles))
   end
   self:fit_size(width, nil, max_width, nil)
   self:fit_size(nil, self.textrect.num_wrapped_lines, nil, max_height)
end

function ThemedTextWindowClass:_history_filename()
   local plugin = GetPluginID()
   local suffix = self.id == plugin and "" or "_" .. utils.hash(self.id)
   local name = GetWorldID() .. "_" .. plugin .. suffix
   if self.options.persist_history then
      return GetInfo(85):gsub("^%.\\", GetInfo(66)) .. name .. "_history.txt"
   end
   return GetInfo(66) .. name .. "_temp_data.txt"
end

-- Caller-supplied files stay open. Temporary history is valid only in the current world session.
function ThemedTextWindowClass:save_history(file)
   assert(self.id, "Cannot save history after the window has been deleted")
   if file then
      return self:_write_history(file)
   end
   local path = self:_history_filename()
   local output = assert(io.open(path, "wb"))
   local saved, failure = pcall(function()
      if not self.options.persist_history then
         assert(output:write(tostring(GetInfo(306)), "\n"))
      end
      self:_write_history(output)
   end)
   local closed, close_failure = output:close()
   if not saved or not closed then
      os.remove(path)
      error(failure or close_failure, 0)
   end
end

function ThemedTextWindowClass:restore_history(file)
   assert(self.id, "Cannot restore history after the window has been deleted")
   if file then
      return self:_read_history(file)
   end
   local path = self:_history_filename()
   local input, message, code = io.open(path, "rb")
   if input then
      local restored, failure = pcall(function()
         if not self.options.persist_history then
            local session, reason = input:read("*l")
            assert(session, reason or "Missing world session in window history")
            if session ~= tostring(GetInfo(306)) then return end
         end
         self:_read_history(input)
      end)
      input:close()
      if not restored then error(failure, 0) end
      if not self.options.persist_history then assert(os.remove(path)) end
   elseif code ~= 2 then
      error(message, 0)
   end
end

function ThemedTextWindowClass:_write_history(output)
   local tabs = {
      current_tab = self.current_tab,
      highlight_mode = self.highlight_mode,
   }
   for i, tab in ipairs(self.tabs) do
      tabs[i] = {name = tab.name, utf8 = tab.utf8, unread = tab.unread, has_text = tab.rect.num_raw_lines > 0}
   end
   assert(output:write(serialize.save_simple(tabs), "\n\n"))
   for i, tab in ipairs(self.tabs) do
      if tabs[i].has_text then
         local contents = tab.rect:serializeContents()
         assert(output:write(utils.base64encode(utils.compress(contents, 1)), "\n"))
      end
   end
end

function ThemedTextWindowClass:_read_history(input)
   -- A blank line separates the tab settings from the TextRect records.
   local header = {}
   while true do
      local line, message = input:read("*l")
      assert(line, message or "Incomplete text window history header")
      if line == "" then break end
      header[#header + 1] = line
   end
   local saved = setfenv(assert(loadstring("return " .. table.concat(header, "\n"))), {})()
   assert(type(saved) == "table" and #saved > 0
      and (saved.highlight_mode == nil or saved.highlight_mode == 0 or saved.highlight_mode == 2),
      "Invalid text window history header")
   local current = saved.current_tab
   if current == nil then current = 1 end
   assert(type(current) == "number" and current % 1 == 0 and current >= 1 and current <= #saved,
      "Invalid current tab in window history")

   -- Use separate font and hotspot IDs. A failed read must leave the live tabs intact.
   local tabs, bar = {}, self:_create_button_bar()
   local top, right, bottom
   local ok, failure = pcall(function()
      for i = 1, #saved do
         local history = saved[i]
         assert(type(history) == "table" and type(history.has_text) == "boolean", "Invalid tab in window history")
         tabs[i] = self:_new_tab(bar, self.last_tab_id + i, history.name, history.utf8)
      end
      bar:select(tabs[current].id)
      top, right, bottom = self:_tab_bounds(#tabs > 1 and bar)
      for i, tab in ipairs(tabs) do
         self:_make_rect(tab, top, right, bottom)
         local history = saved[i]
         if history.has_text then
            local line, message = input:read("*l")
            assert(line, message or "Missing TextRect history")
            tab.rect:deserializeContents(assert(utils.decompress(utils.base64decode(line))), true)
         end
         if history.unread then
            for group, unread in pairs(history.unread) do
               assert(type(group) == "string" and unread == true, "Invalid unread group in window history")
            end
            tab.unread = history.unread
            bar:set_highlight(tab.id, true)
         end
      end
   end)
   if not ok then
      self:_release_tabs(tabs, bar)
      error(failure, 0)
   end

   self:_release_tabs(self.tabs, self.button_bar)
   self.tabs, self.button_bar = tabs, bar
   -- The saved lines already wrap at these bounds. Rewrapping moves the scroll position.
   self.text_top, self.text_right, self.text_bottom = top, right, bottom
   self.last_tab_id = tabs[#tabs].id
   self.tabs_configured = true
   self.highlight_mode = saved.highlight_mode or 2
   self:_activate_tab(current)
   self:_redraw(false)
end

local function sanitize_filename(str)
   str = string.gsub(str, "[^%w%s()_-]", "")
   return Trim(str or "")
end

function ThemedTextWindowClass:log_to_file(multiline_styles, prefix)
   assert(self.file_suffix, "log_to_file requires file_suffix")
   local log_text

   if self.log_colour_codes == 0 then
      log_text = strip_colours_from_styles(multiline_styles)
   else
      log_text = StylesToColours(multiline_styles)
   end

   local directory = GetInfo(58):gsub("^.\\", GetInfo(56))
   local basename = sanitize_filename(GetInfo(2))..self.file_suffix
   local filename = directory..basename
   local f, err = io.open(filename, "a+")
   if f then
      assert(f:write((prefix or "")..log_text.."\n"))
      local split = self.log_file_size > 0 and assert(f:seek("end")) >= self.log_file_size * 1048576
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
      ColourNote("white", "red", (self.raw_title or self.id).." could not open the log file." )
      ColourNote("white", "red", err)
      ColourNote("white", "red", "Check the log directory or turn off file logging in "..(self.raw_title or self.id)..".")
   end
end

function ThemedTextWindowClass:get_menu_items()
   return self:_build_menu(self._add_text_menu_items)
end

function ThemedTextWindowClass:_add_text_menu_items(add_items, window_items, file_items, tab_items)
   if tab_items then add_items(tab_items) end
   add_items({
      {self:_has_tab_bar() and "Clear Tab" or "Clear", function() self:clear_tab() end},
      {"-"},
   })
   if window_items then add_items(window_items) end
   add_items({{"Configure Font", function()
      local font = utils.fontpicker(self.font_name, self.font_size)
      if font then
         self:_set_font(font.name, font.size)
         if self.options.use_text_font_for_title then self:_redraw(false) else self:draw() end
      end
   end}})
   if self.file_suffix then
      add_items({
         {">Logging to File", ""},
         {
            self.should_log_to_file and "Disable" or "Enable",
            function()
               self.should_log_to_file = not self.should_log_to_file
               SaveState()
               if not self.should_log_to_file then
                  ColourNote("yellow", "", "Logging to file is now DISABLED.")
               else
                  ColourNote("yellow", "", "Logging to file is now ENABLED.")
               end
            end
         },
         {
            ((self.log_colour_codes == 1) and "+" or "").."Log with Color Codes",
            function()
               self.log_colour_codes = (((0 == self.log_colour_codes) and 1) or 0)
               if self.log_colour_codes == 0 then
                  ColourNote("yellow", "", "Color codes will be stripped from the log file.")
               else
                  ColourNote("yellow", "", "Color codes will be included in the log file.")
               end
            end
         },
      })
      if file_items then add_items(file_items) end
      add_items({
         {"-", ""},
         {
            "Set Log File Split Size ("..((self.log_file_size == 0) and "None" or (tostring(self.log_file_size).."MB"))..")",
            function()
               local ls = nil
               while not ls do
                  ls = utils.inputbox("Input a size in MB. (0 for None)", "Log File Split Size", self.log_file_size, "", 10, {prompt_height = 16, box_width = 180, box_height = 130, reply_width = 40, reply_height = 20})
                  if not ls then
                     return
                  end
                  ls = tonumber(ls)
               end
               self.log_file_size = ls
               if self.log_file_size == 0 then
                  ColourNote("yellow", "", "Log file will not be split.")
               else
                  ColourNote("yellow", "", "Log files will be split at "..self.log_file_size.." MB.")
               end
            end
         },
         {"<", ""},
      })
   end
   if self:_has_tab_bar() then
      add_items({
         {">Tab Highlighting On New Messages", ""},
         {
            ((self.highlight_mode == 0) and "+" or "").."Always Highlight On New Message If Not Active",
            function()
               self.highlight_mode = 0
            end
         },
         {
            ((self.highlight_mode == 2) and "+" or "").."Highlight If New Message Not Shown In Active Tab",
            function()
               self.highlight_mode = 2
            end
         },
         {"<", ""},
      })
   end
end


function ThemedTextWindowClass:_save_configuration()
   self:save_geometry()
   local function save(name, value)
      SetVariable(self.settings_prefix .. name, value)
   end
   if self.tabs_configured then
      local names = {}
      for i, tab in ipairs(self.tabs) do
         names[i] = tab.name and tab.utf8 and {name = tab.name, utf8 = true} or tab.name or ""
      end
      save("tabs_names", serialize.save("tabs_names", names))
      save("current_tab", self.current_tab)
      save("tab_highlight_mode", self.highlight_mode)
   end
   if self.font_changed then
      save("font_name", self.font_name)
      save("font_size", self.font_size)
   end
   if self.file_suffix then
      save("log_to_file", self.should_log_to_file and 1 or 0)
      save("log_colour_codes", self.log_colour_codes)
      save("log_file_size", self.log_file_size)
   end
   if self.options.persist_history then self:save_history() end
end

function ThemedTextWindowClass:_initialize_contents(options)
   local id = self.id
   local prefix = id == GetPluginID() and "" or "tabbed_log_id_" .. id .. "_"
   local function setting(name) return GetVariable(prefix .. name) end
   local function read_table(name)
      local saved = setting(name)
      if saved then
         local values = {}
         setfenv(assert(loadstring(saved)), values)()
         return values[name]
      end
   end

   self.tabs = {}
   self.options = copytable.shallow(options)
   if self.options.add_copy_right_click_options == nil then
      self.options.add_copy_right_click_options = options.text_copyable
   end
   self.settings_prefix = prefix
   self.line_spacing = tonumber(GetVariable("themed_miniwindow_line_spacing"..id)) or options.line_spacing
   self.default_font_name = options.text_font_name or TextRect_defaults.font_name
   self.default_font_size = options.text_font_size or TextRect_defaults.font_size
   self.font_name = setting("font_name") or self.default_font_name
   self.font_size = tonumber(setting("font_size")) or self.default_font_size
   if options.use_text_font_for_title then
      self:_set_title_font(self.font_name, self.font_size)
   else
      self:_set_title_font(options.title_font_name, options.title_font_size)
   end
   if options.text_scrollable then self.min_drag_height = 100 end
   self.file_suffix = options.file_suffix
   if self.file_suffix then
      self.should_log_to_file = tonumber(setting("log_to_file")) == 1
      self.log_colour_codes = tonumber(setting("log_colour_codes")) or 1
      self.log_file_size = tonumber(setting("log_file_size")) or 0
   end

   local tab_names = read_table("tabs_names") or options.tab_names or {}
   if #tab_names == 0 then tab_names = {""} end
   self.highlight_mode = tonumber(setting("tab_highlight_mode")) or 2
   local current = math.max(1, math.min(tonumber(setting("current_tab")) or 1, #tab_names))
   self.tabs_configured = options.tab_names ~= nil or #tab_names > 1
   self.button_bar = self:_create_button_bar()
   self.last_tab_id = 0
   for i = 1, #tab_names do
      local name, utf8 = tab_names[i]
      if type(name) == "table" then
         name, utf8 = name.name, name.utf8
         assert(type(name) == "string", "A tab name must be a string")
      end
      self:_append_tab(name, utf8)
   end
   self.button_bar:select(current)
   self:_activate_tab(current)
   if options.persist_history then self:restore_history() end
   self:_layout_tabs(false)
   if not options.defer_showing then self:_draw_contents() end
end

local function ThemedTextWindow(
   id, default_left_position, default_top_position, default_width, default_height, title, title_alignment,
   is_closeable, resizeable, text_scrollable, text_selectable, add_copy_right_click_options, url_hyperlinks,
   autowrap,
   title_font_name, title_font_size, text_font_name, text_font_size, text_max_lines, text_padding,
   defer_showing, body_is_transparent, line_spacing, close_button_tooltip,
   do_after_dressing, right_click_menu, help_mouseover_lines, on_help_click,
   drag_cursor, drag_tooltip, drag_area_handlers, on_delete, use_text_font_for_title,
   show_scrollback_marker, text_selection_callback, column_guide, tab_names, persist_history,
   button_style, horizontal_gap, vertical_gap, left_margin, right_margin, top_margin, bottom_margin,
   columnar, column_width, fill_width, file_suffix
)
   local options = id
   if type(id) ~= "table" then
      options = {
         id = id, default_left_position = default_left_position, default_top_position = default_top_position,
         default_width = default_width, default_height = default_height, title = title, title_alignment = title_alignment,
         is_closeable = is_closeable, resizeable = resizeable, text_scrollable = text_scrollable,
         text_selectable = text_selectable, add_copy_right_click_options = add_copy_right_click_options,
         url_hyperlinks = url_hyperlinks,
         autowrap = autowrap, title_font_name = title_font_name, title_font_size = title_font_size,
         text_font_name = text_font_name, text_font_size = text_font_size, text_max_lines = text_max_lines,
         text_padding = text_padding, defer_showing = defer_showing, body_is_transparent = body_is_transparent,
         line_spacing = line_spacing, close_button_tooltip = close_button_tooltip,
         do_after_dressing = do_after_dressing, right_click_menu = right_click_menu,
         help_mouseover_lines = help_mouseover_lines, on_help_click = on_help_click,
         drag_cursor = drag_cursor, drag_tooltip = drag_tooltip, drag_area_handlers = drag_area_handlers,
         on_delete = on_delete,
         use_text_font_for_title = use_text_font_for_title, show_scrollback_marker = show_scrollback_marker,
         text_selection_callback = text_selection_callback, column_guide = column_guide,
         tab_names = tab_names, persist_history = persist_history,
         button_style = button_style, horizontal_gap = horizontal_gap, vertical_gap = vertical_gap,
         left_margin = left_margin, right_margin = right_margin, top_margin = top_margin, bottom_margin = bottom_margin,
         columnar = columnar, column_width = column_width, fill_width = fill_width, file_suffix = file_suffix,
      }
      -- Earlier positional calls passed window_options here.
      if type(do_after_dressing) == "table" then
         options.do_after_dressing = nil
         for key, value in pairs(do_after_dressing) do options[key] = value end
      end
   end
   local resizer_type
   if options.resizeable then resizer_type = options.text_scrollable and Theme.RESIZER_FULL or Theme.RESIZER_DEMI end
   return ThemedTextWindowClass:_new(options, resizer_type)
end

return ThemedTextWindow
