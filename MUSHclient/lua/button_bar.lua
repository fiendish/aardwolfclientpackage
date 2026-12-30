-- Draw a button bar in an existing miniwindow with a loaded font.
-- Call set_bounds(left, top, right, max_bottom) with inclusive pixel coordinates.
-- Omit max_bottom to allow any height. set_bounds() returns false if the bar cannot fit.
-- Use minimum_width() and height(width) to measure the bar.
-- After WindowFont changes the bar's font, the next height() or draw() updates
-- button sizes. Pass true as the third argument to add() for a UTF-8 label.
--
-- The default style is Theme.STYLE_3D. The default selection mode is Theme.BUTTON_SELECT_CLICK.
-- Style and selection mode names are case-insensitive.
-- Theme.STYLE_TAB moves the selected button's row to the bottom.
-- Other styles keep the row order. Theme.STYLE_TRANSPARENT shows the window behind
-- idle buttons on a transparent miniwindow. Gaps and margins are in pixels.
-- After wrapping, fill_width expands rows above the bottom row when adding up
-- to half of each button's width can fill the available space. In columnar
-- mode, the widest button sets the base column width. Set column_width to fix
-- the column width and disable fill_width.
--
-- Buttons keep their IDs when renamed or moved. A missing label shows the
-- button's position. Call draw() after changing the bar in code. Either mouse button clears
-- the button's highlight and applies the selection mode. Theme.BUTTON_SELECT_CLICK keeps
-- buttons inactive. Theme.BUTTON_SELECT_TOGGLE allows one active button.
-- Theme.BUTTON_SELECT_MULTITOGGLE toggles each button independently.
-- Set require_selection to true to activate the first
-- button and keep at least one active while the bar has buttons. Multitoggle
-- supports the flat, transparent, and 3D styles. After the bar draws and requests a repaint,
-- on_left_click receives the button ID, its new active state, and its position.
-- Left-clicking the last required active button skips on_left_click.
-- A right click applies the selection on release, then calls on_right_click(id, position).
-- It can open a menu even when the button must stay active. A right click in empty
-- space keeps the selection and passes the single-toggle selection, or nil.
-- on_redraw() can draw other content after the bar draws on a press or hover.
--
-- disable() removes the hotspots until the next draw(). draw() also restores
-- hotspots removed or replaced through the plugin's wrapped MUSHclient calls.
require "mw_theme_base"
local check = require "check"
local events = require "miniwindow_events"

local ButtonBar = {}
ButtonBar.__index = ButtonBar

local default_horizontal_margin = 5
local default_top_margin = 2
local default_bottom_margin = 1
local default_vertical_gap = 3
local vertical_padding = 4

local bars = setmetatable({}, {__mode = "k"})
local hotspot_buttons = {}
local registering_bar
local pending_redraws = {}

local function label(button)
   return button.label or tostring(button.position)
end

local function get_button(bar, id)
   return assert(bar.by_id[id], "Unknown button ID: " .. tostring(id))
end

local function forget_button_hotspot(button)
   hotspot_buttons[button.hotspot] = nil
   button.bar.drawn[button] = nil
end

local function forget_hotspot(win, id)
   local button = hotspot_buttons[id]
   if button and tostring(button.bar.win) == tostring(win) then forget_button_hotspot(button) end
end

local function forget_window_hotspots(win)
   win = tostring(win)
   for _, button in pairs(hotspot_buttons) do
      if tostring(button.bar.win) == win then forget_button_hotspot(button) end
   end
end

local function watch_window_call(name, on_success)
   events.on(name, function(win, ...)
      if type(win) ~= "userdata" then
         on_success(win, ...)
      elseif win:GetWorldID() == GetWorldID() then
         on_success(...)
      end
   end)
end

watch_window_call("WindowDelete", forget_window_hotspots)
watch_window_call("WindowDeleteAllHotspots", forget_window_hotspots)
watch_window_call("WindowCreate", function(win, left, top, width, height, position, flags)
   if bit.band(flags, miniwin.create_keep_hotspots) == 0 then forget_window_hotspots(win) end
end)
watch_window_call("WindowDeleteHotspot", forget_hotspot)
watch_window_call("WindowFont", function(win, font)
   win, font = tostring(win), tostring(font)
   for bar in pairs(bars) do
      if tostring(bar.win) == win and tostring(bar.font) == font then
         bar.rows, bar.button_height = nil, nil
      end
   end
end)
watch_window_call("WindowAddHotspot", function(win, id)
   local button = hotspot_buttons[id]
   if button and button.installing and tostring(button.bar.win) == tostring(win) then
      -- Expect one successful add. A second add of the same hotspot replaces it.
      button.installing = nil
   else
      forget_hotspot(win, id)
   end
end)

local function remove_hotspot(bar, button)
   local status = WindowDeleteHotspot(bar.win, button.hotspot)
   if status ~= error_code.eHotspotNotInstalled and status ~= error_code.eNoSuchWindow then check(status) end
   forget_button_hotspot(button)
end

local function request_redraw(bar)
   if not registering_bar then
      bar:draw()
      if bar.on_redraw then bar.on_redraw() end
      BufferedRepaint()
   elseif registering_bar ~= bar then
      pending_redraws[bar] = true
   end
end

local function margin_key(edge)
   assert(edge == "left" or edge == "right" or edge == "top" or edge == "bottom",
      "Unknown button bar edge: " .. tostring(edge))
   return edge .. "_margin"
end

local function measure_buttons(bar)
   local padding = Theme.HORIZONTAL_BUTTON_PADDING or 20
   if bar.button_height and bar.padding == padding then return end

   local font_height = WindowFontInfo(bar.win, bar.font, 1)
   assert(type(font_height) == "number" and font_height > 0, "Invalid button bar font")
   local widest = 0
   for _, button in ipairs(bar.order) do
      local text = label(button)
      local width = WindowTextWidth(bar.win, bar.font, text, button.utf8)
      assert(width >= 0, "Could not measure a button label")
      button.text_width = width
      button.natural_width = math.max(1, width + 2 * padding)
      widest = math.max(widest, button.natural_width)
   end
   bar.button_height, bar.widest_button = font_height + 2 * vertical_padding, widest
   bar.padding, bar.rows = padding, nil
end

local function width_growth_limit(button)
   return math.floor((button.right - button.left) / 2)
end

local function fill_row(buttons, first, last, right)
   local extra = right - buttons[last].right
   if extra <= 0 then return end

   local remaining_capacity = 0
   for i = first, last do
      remaining_capacity = remaining_capacity + width_growth_limit(buttons[i])
   end
   if remaining_capacity < extra then return end

   local count = last - first + 1
   local shift = 0
   for i = first, last do
      local target = i == last and extra or math.floor(extra * (i - first + 1) / count)
      local button = buttons[i]
      local capacity = width_growth_limit(button)
      remaining_capacity = remaining_capacity - capacity
      -- Add more than the even share if the following buttons cannot take the rest.
      local next_shift = math.max(math.min(target, shift + capacity), extra - remaining_capacity)
      button.left = button.left + shift
      button.right = button.right + next_shift
      button.text_inset = button.text_inset + math.floor((next_shift - shift) / 2)
      shift = next_shift
   end
   return true
end

local function fill_columns(buttons, rows, bottom_row, right)
   local column_row = bottom_row == 1 and 2 or 1
   local first_column = rows[column_row]
   local column_count = rows[column_row + 1] - first_column
   if not fill_row(buttons, first_column, rows[column_row + 1] - 1, right) then return end

   for row = column_row + 1, #rows - 1 do
      if row ~= bottom_row and rows[row + 1] - rows[row] == column_count then
         local first = rows[row]
         for i = first, rows[row + 1] - 1 do
            local button, column = buttons[i], buttons[first_column + i - first]
            button.left, button.right = column.left, column.right
         end
      end
   end
end

-- Supply rows to place the buttons. Omit it to count rows at a proposed width.
local function pack_rows(bar, width, rows)
   assert(width >= bar:minimum_width(), "Button bar width must leave room for a button")
   local origin = bar.left or 0
   local left = origin + (bar.left_margin or default_horizontal_margin)
   local right = origin + width - (bar.right_margin or default_horizontal_margin)
   local gap = bar.horizontal_gap or (bar.style == Theme.STYLE_TAB and 0 or 2)
   local column_width = bar.columnar and (bar.column_width or bar.widest_button)
   local x, count = left, 0
   for i, button in ipairs(bar.order) do
      local button_width = column_width or button.natural_width
      if i == 1 or (x > left and x + button_width > right) then
         count = count + 1
         if rows then rows[count] = i end
         x = left
      end
      local button_right = math.min(x + button_width, right)
      if rows then
         button.row, button.left, button.right = count, x, button_right
         button.text_inset = bar.padding
      end
      x = button_right + gap
   end
   return count, right
end

local function bottom_row_index(bar, last)
   return bar.style == Theme.STYLE_TAB and bar.active and bar.active.row or last
end

local function layout(bar)
   assert(bar.width, "Set the button bar bounds before drawing")
   measure_buttons(bar)
   if bar.rows then return end

   local rows = {}
   local count, right = pack_rows(bar, bar.width, rows)
   rows[count + 1] = #bar.order + 1 -- Exclusive end of the last row.
   local bottom_row = bottom_row_index(bar, count)
   if bar.columnar then
      if bar.fill_width and not bar.column_width and count > 1 then
         fill_columns(bar.order, rows, bottom_row, right)
      end
      for _, button in ipairs(bar.order) do
         local spare = button.right - button.left - button.natural_width
         button.text_inset = bar.padding + math.max(0, math.floor(spare / 2))
      end
   elseif bar.fill_width then
      for row = 1, count do
         if row ~= bottom_row then fill_row(bar.order, rows[row], rows[row + 1] - 1, right) end
      end
   end
   bar.rows = rows
end

local function row_step(bar)
   return bar.button_height + (bar.vertical_gap or default_vertical_gap)
end

local function displayed_row(slot, last, bottom_row)
   if slot == last then return bottom_row end
   return slot < bottom_row and slot or slot + 1
end

local function add_hotspot(bar, button, left, top, right, bottom)
   local hotspot = button.hotspot
   local hover, press
   local cursor = miniwin.cursor_arrow
   if button ~= bar.menu_hotspot then
      hover, press = "ButtonBarHotspots.hover", "ButtonBarHotspots.press"
      cursor = miniwin.cursor_hand
   end
   hotspot_buttons[hotspot] = button
   bar.drawn[button] = {left = left, top = top, right = right, bottom = bottom}
   -- Adding a hotspot can send hover events to this bar and to another bar.
   local previous = registering_bar
   registering_bar = bar
   button.installing = true
   local ok, status = pcall(WindowAddHotspot, bar.win, hotspot, left, top, right, bottom,
      hover, hover, press, nil, "ButtonBarHotspots.release", "", cursor, 0)
   button.installing = nil
   registering_bar = previous
   if not ok or status ~= error_code.eOK then
      forget_button_hotspot(button)
      if not ok then error(status, 0) end
      check(status)
   end
end

local function place_hotspot(bar, button, left, top, right, bottom)
   local bounds = bar.drawn[button]
   if bounds then
      -- Edge-relative hotspot bounds can move when the window resizes.
      if right >= 1 and bottom >= 1
         and bounds.left == left and bounds.top == top and bounds.right == right and bounds.bottom == bottom then
         return
      end
      local status = WindowMoveHotspot(bar.win, button.hotspot, left, top, right, bottom)
      if status ~= error_code.eHotspotNotInstalled then
         check(status)
         bounds.left, bounds.top, bounds.right, bounds.bottom = left, top, right, bottom
         return
      end
   end
   add_hotspot(bar, button, left, top, right, bottom)
end

-- MUSHclient treats nonpositive right and bottom coordinates as offsets from the far edge.
local function fill_rect(win, left, top, right, bottom, color)
   if right > 0 and bottom > 0 then
      WindowRectOp(win, miniwin.rect_fill, left, top, right, bottom, color)
   end
end

local function draw_tab(win, left, top, right, bottom, radius_y, fill)
   local outline = Theme.THREE_D_HIGHLIGHT
   local width = right - left
   if width <= 2 then
      fill_rect(win, left, top, right, bottom, outline)
      return
   end

   local center_y = top + radius_y
   local ellipse_bottom = center_y + radius_y
   if center_y > 0 and width <= 16 then
      -- At this width the two rounded corners form one half ellipse.
      WindowCircleOp(win, miniwin.circle_chord, left, top, right, ellipse_bottom,
         outline, miniwin.pen_solid, 1, fill, miniwin.brush_solid, right, center_y + 1, left, center_y + 1)
   elseif center_y > 0 then
      local left_center, right_center = left + 8, right - 8
      if left + 16 > 0 then
         WindowCircleOp(win, miniwin.circle_pie, left, top, left + 16, ellipse_bottom,
            outline, miniwin.pen_solid, 1, fill, miniwin.brush_solid, left_center, top, left, center_y + 1)
      end
      WindowCircleOp(win, miniwin.circle_pie, right - 16, top, right, ellipse_bottom,
         outline, miniwin.pen_solid, 1, fill, miniwin.brush_solid, right, center_y + 1, right_center - 1, top)
      fill_rect(win, left_center, top + 1, right_center + 1, center_y, fill)
      WindowLine(win, left_center, top, right_center + 1, top, outline, miniwin.pen_solid, 1)
   end
   fill_rect(win, left, center_y, right, bottom, outline)
   fill_rect(win, left + 1, center_y, right - 1, bottom, fill)
end

local function paint_button(bar, button, top, bottom, divider_y, hovered, transparent_color)
   if button.right <= 0 or divider_y < 0 then return end
   local active = button.active
   local background, text = transparent_color or Theme.CLICKABLE, Theme.CLICKABLE_TEXT
   if active then
      if transparent_color then
         background, text = Theme.CLICKABLE_TEXT, Theme.CLICKABLE
      else
         background, text = Theme.PRIMARY_BODY, Theme.BODY_TEXT
      end
   elseif hovered then
      background, text = Theme.CLICKABLE_HOVER, Theme.CLICKABLE_HOVER_TEXT
   elseif button.highlight then
      background, text = Theme.CLICKABLE_HOT, Theme.CLICKABLE_HOT_TEXT
   end

   local left, right = button.left, button.right
   if bar.style == Theme.STYLE_3D then
      local tinted = not active and (hovered or button.highlight)
      -- The theme uses inclusive right and bottom coordinates.
      Theme.Draw3DTextBox(bar.win, bar.font, left, top, label(button), button.utf8, active, bar.padding, nil,
         right - left - 1, bottom - top - 1, tinted and background or nil, tinted and text or nil,
         bar.columnar and bar.padding or 0, button.text_width)
      return
   end

   local text_left, text_right = left + button.text_inset, right
   local text_top, text_bottom = top + vertical_padding, bottom - vertical_padding
   if bar.style == Theme.STYLE_TAB then
      draw_tab(bar.win, left, top, right, divider_y + 1, 2 + text_bottom - text_top, background)
   else
      WindowCircleOp(bar.win, miniwin.circle_rectangle, left, top, right, bottom,
         Theme.THREE_D_HIGHLIGHT, miniwin.pen_solid, 1, background, miniwin.brush_solid)
      text_left, text_right = math.max(text_left, left + 1), right - 1
   end

   if bar.columnar then text_right = math.min(text_right, right - bar.padding) end
   if text_left < text_right and text_right > 0 and text_bottom > 0 then
      local width = WindowText(bar.win, bar.font, label(button), text_left, text_top,
         text_right, text_bottom, text, button.utf8)
      assert(width >= 0, "Could not draw a button label")
   end
end

local function paint_row(bar, row, top, bottom, is_bottom_row, hover_x, transparent_color)
   local divider_y = is_bottom_row and bar.bottom_margin == 0 and bottom - 1 or bottom
   for i = bar.rows[row], bar.rows[row + 1] - 1 do
      local button = bar.order[i]
      if button ~= bar.active then
         local hovered = hover_x and hover_x >= button.left and hover_x < button.right
         paint_button(bar, button, top, bottom, divider_y, hovered, transparent_color)
      end
   end
   if bar.style == Theme.STYLE_TAB then
      local line_color = is_bottom_row and Theme.THREE_D_HIGHLIGHT or Theme.THREE_D_SOFTSHADOW
      WindowLine(bar.win, bar.left, divider_y, bar.left + bar.width, divider_y,
         line_color, miniwin.pen_solid + miniwin.pen_endcap_flat, 1)
   end
   if bar.active and bar.active.row == row then
      paint_button(bar, bar.active, top, bottom, divider_y, false, transparent_color)
   end
end

-- Public interface.
function ButtonBar.new(win, font, selection_mode, require_selection, style, on_left_click, on_right_click, on_redraw,
   left, top, width, horizontal_gap, vertical_gap, fill_width, columnar, column_width)
   if selection_mode == nil then selection_mode = Theme.BUTTON_SELECT_CLICK end
   local mode = type(selection_mode) == "string" and selection_mode:lower()
   assert(mode == Theme.BUTTON_SELECT_CLICK or mode == Theme.BUTTON_SELECT_TOGGLE or mode == Theme.BUTTON_SELECT_MULTITOGGLE,
      "Unknown button bar selection mode: " .. tostring(selection_mode))
   assert(require_selection == nil or type(require_selection) == "boolean", "require_selection must be a boolean")
   assert(not require_selection or mode ~= Theme.BUTTON_SELECT_CLICK, "Click buttons cannot require a selection")
   local bar = setmetatable({
      win = win,
      font = assert(font, "A button bar needs a font ID"),
      selection_mode = mode,
      require_selection = require_selection == true,
      active_count = 0,
      on_left_click = on_left_click,
      on_right_click = on_right_click,
      on_redraw = on_redraw,
      order = {},
      by_id = {},
      drawn = {},
   }, ButtonBar)
   if style == nil then style = Theme.STYLE_3D end
   bar:set_style(style)
   if width ~= nil then
      left = left or 0
      bar:set_bounds(left, top or 0, left + width - 1)
   end
   if horizontal_gap ~= nil then bar:set_horizontal_gap(horizontal_gap) end
   if vertical_gap ~= nil then bar:set_vertical_gap(vertical_gap) end
   if fill_width then bar:set_fill_width(fill_width) end
   if columnar then bar:set_columnar(columnar) end
   if column_width ~= nil then bar:set_column_width(column_width) end
   if on_right_click then
      -- MUSHclient tests hotspots in ID order. Test the buttons before the bar.
      bar.menu_hotspot = {bar = bar, hotspot = "z_ButtonBar_" .. GetUniqueID()}
   end
   bars[bar] = true
   return bar
end

function ButtonBar:set_style(value)
   local style = type(value) == "string" and value:upper()
   assert(style == Theme.STYLE_3D or style == Theme.STYLE_FLAT
      or style == Theme.STYLE_TAB or style == Theme.STYLE_TRANSPARENT, "Unknown button bar style: " .. tostring(value))
   assert(style ~= Theme.STYLE_TAB or self.selection_mode ~= Theme.BUTTON_SELECT_MULTITOGGLE,
      "Theme.STYLE_TAB does not support multitoggle")
   if self.style == style then return false end
   self.style = style
   self.rows = nil
   return true
end

function ButtonBar:set_bounds(left, top, right, max_bottom)
   local width = right - left + 1
   assert(width >= 0, "Button bar width must be at least zero")
   if width < self:minimum_width() then return false end

   if max_bottom ~= nil and top + self:height(width) - 1 > max_bottom then return false end
   if self.left ~= left or self.width ~= width then self.rows = nil end
   self.left, self.top, self.width = left, top, width
   return true
end

function ButtonBar:get_margin(edge)
   return self[margin_key(edge)]
end

function ButtonBar:set_margin(edge, margin)
   local key = margin_key(edge)
   assert(margin == nil or (type(margin) == "number" and margin >= 0 and margin % 1 == 0),
      "Button bar margin must be a nonnegative integer")
   if self[key] ~= margin then
      self[key] = margin
      if edge == "left" or edge == "right" then self.rows = nil end
   end
end

function ButtonBar:set_horizontal_gap(gap)
   assert(gap == nil or gap >= 0, "Horizontal button gap must be at least zero")
   if self.horizontal_gap ~= gap then
      self.horizontal_gap = gap
      self.rows = nil
   end
end

ButtonBar.set_gap = ButtonBar.set_horizontal_gap

function ButtonBar:set_vertical_gap(gap)
   assert(gap == nil or (type(gap) == "number" and gap >= 0 and gap % 1 == 0),
      "Vertical button gap must be a nonnegative integer")
   self.vertical_gap = gap
end

function ButtonBar:set_fill_width(enabled)
   local fill_width = enabled and true or nil
   if self.fill_width ~= fill_width then
      self.fill_width = fill_width
      self.rows = nil
   end
end

function ButtonBar:set_columnar(enabled)
   local columnar = enabled and true or nil
   if self.columnar ~= columnar then
      self.columnar = columnar
      self.rows = nil
   end
end

function ButtonBar:set_column_width(width)
   assert(width == nil or (type(width) == "number" and width >= 1 and width % 1 == 0),
      "Column width must be a positive integer")
   if self.column_width ~= width then
      self.column_width = width
      self.rows = nil
   end
end

local function set_label(button, name, utf8)
   assert(name == nil or type(name) == "string", "A button label must be a string")
   assert(utf8 == nil or type(utf8) == "boolean", "utf8 must be a boolean")
   button.label = name
   button.utf8 = utf8 == true
   button.bar.rows, button.bar.button_height = nil, nil
end

function ButtonBar:add(id, name, utf8)
   assert(type(id) == "string" or type(id) == "number", "A button ID must be a string or a number")
   assert(not self.by_id[id], "Duplicate button ID: " .. tostring(id))
   local button = {
      id = id,
      active = false,
      position = #self.order + 1,
      bar = self,
      hotspot = "ButtonBar_" .. GetUniqueID(),
   }
   set_label(button, name, utf8)
   self.order[button.position] = button
   self.by_id[id] = button
   if self.require_selection and button.position == 1 then self:select(id) end
   return id
end

function ButtonBar:rename(id, name, utf8)
   set_label(get_button(self, id), name, utf8)
end

function ButtonBar:remove(id)
   local button = get_button(self, id)
   if self.drawn[button] then remove_hotspot(self, button) end
   local position = button.position
   table.remove(self.order, position)
   self.by_id[id] = nil
   for i = position, #self.order do
      self.order[i].position = i
   end
   self.rows, self.button_height = nil, nil
   if button.active then
      self.active_count = self.active_count - 1
      if self.active == button then self.active = nil end
      if self.require_selection and self.active_count == 0 then
         local neighbor = self.order[position] or self.order[position - 1]
         if neighbor then self:select(neighbor.id) end
      end
   end
   if #self.order == 0 and self.menu_hotspot and self.drawn[self.menu_hotspot] then
      remove_hotspot(self, self.menu_hotspot)
   end
end

function ButtonBar:select(id, active)
   local button = get_button(self, id)
   if active == nil then active = true end
   assert(type(active) == "boolean", "Button selection must be true or false")
   assert(not active or self.selection_mode ~= Theme.BUTTON_SELECT_CLICK, "Click buttons cannot stay active")
   if button.active == active then return false end
   if not active and self.require_selection and self.active_count == 1 then return false end
   if self.selection_mode == Theme.BUTTON_SELECT_TOGGLE then
      local previous = self.active
      if previous then previous.active = false end
      self.active = active and button or nil
      self.active_count = active and 1 or 0
      if self.rows and self.style == Theme.STYLE_TAB and self.fill_width then
         local last = #self.rows - 1
         if (previous and previous.row or last) ~= bottom_row_index(self, last) then self.rows = nil end
      end
   else
      self.active_count = self.active_count + (active and 1 or -1)
   end
   button.active = active
   return true
end

function ButtonBar:is_selected(id)
   if id ~= nil then return get_button(self, id).active end
   if self.selection_mode == Theme.BUTTON_SELECT_MULTITOGGLE then
      local ids = {}
      for _, button in ipairs(self.order) do
         if button.active then ids[#ids + 1] = button.id end
      end
      return ids
   end
   return self.active and self.active.id
end

function ButtonBar:set_highlight(id, enabled)
   local button = get_button(self, id)
   local highlight = enabled and true or nil
   local changed = button.highlight ~= highlight
   button.highlight = highlight
   return changed
end

function ButtonBar:button_at(position)
   local button = self.order[position]
   if button then return button.id, label(button), button.utf8 end
end

function ButtonBar:buttons()
   local position = 0
   return function()
      position = position + 1
      return self:button_at(position)
   end
end

function ButtonBar:minimum_width()
   if #self.order == 0 then return 0 end
   return (self.left_margin or default_horizontal_margin) + (self.right_margin or default_horizontal_margin) + 1
end

function ButtonBar:height(width)
   if #self.order == 0 then return 0 end
   local count
   if width == nil then
      layout(self)
      count = #self.rows - 1
   else
      measure_buttons(self)
      count = width == self.width and self.rows and #self.rows - 1 or pack_rows(self, width)
   end
   return (self.top_margin or default_top_margin) + self.button_height
      + (count - 1) * row_step(self) + (self.bottom_margin or default_bottom_margin)
end

function ButtonBar:draw()
   pending_redraws[self] = nil
   if #self.order == 0 then return end
   layout(self)
   local last = #self.rows - 1

   local bottom_row = bottom_row_index(self, last)
   local first_top = self.top + (self.top_margin or default_top_margin)
   local step = row_step(self)
   for slot = 1, last do
      local row = displayed_row(slot, last, bottom_row)
      local top = first_top + (slot - 1) * step
      local bottom = top + self.button_height
      for i = self.rows[row], self.rows[row + 1] - 1 do
         local button = self.order[i]
         place_hotspot(self, button, button.left, top, button.right, bottom)
      end
   end
   local bar_bottom = first_top + (last - 1) * step + self.button_height + (self.bottom_margin or default_bottom_margin)
   if self.menu_hotspot then
      place_hotspot(self, self.menu_hotspot, self.left, self.top, self.left + self.width, bar_bottom)
   end
   local hover_id = WindowInfo(self.win, 19)
   -- A moved hotspot keeps its mouse-over ID until the next mouse event.
   local mouse_x, mouse_y
   local mouse_button = hotspot_buttons[hover_id]
   if mouse_button and mouse_button.bar == self and mouse_button ~= self.menu_hotspot then
      mouse_x, mouse_y = WindowInfo(self.win, 14), WindowInfo(self.win, 15)
   end

   local transparent_color
   if self.style == Theme.STYLE_TRANSPARENT and bit.test(WindowInfo(self.win, 8), miniwin.create_transparent) then
      transparent_color = WindowInfo(self.win, 9)
   end
   fill_rect(self.win, self.left, self.top, self.left + self.width, bar_bottom, transparent_color or Theme.SECONDARY_BODY)
   for slot = 1, last do
      local row = displayed_row(slot, last, bottom_row)
      local top = first_top + (slot - 1) * step
      local bottom = top + self.button_height
      local hover_x = mouse_y and mouse_y >= top and mouse_y < bottom and mouse_x
      paint_row(self, row, top, bottom, slot == last, hover_x, transparent_color)
   end
   if not registering_bar and next(pending_redraws) then
      local redraws = pending_redraws
      pending_redraws = {}
      for bar in pairs(redraws) do request_redraw(bar) end
   end
end

function ButtonBar:disable()
   for button in pairs(self.drawn) do remove_hotspot(self, button) end
   pending_redraws[self] = nil
end

function ButtonBar._disable_in_body(window, keep_bar)
   for bar in pairs(bars) do
      if bar ~= keep_bar and tostring(bar.win) == window.id then
         for _, bounds in pairs(bar.drawn) do
            if bounds.bottom > window.bodytop and bounds.top <= window.bodybottom
               and bounds.right > window.bodyleft and bounds.left <= window.bodyright then
               bar:disable()
               break
            end
         end
      end
   end
end

function ButtonBar:destroy()
   self:disable()
   self.order, self.by_id, self.active = {}, {}, nil
   self.active_count = 0
   self.rows, self.button_height = nil, nil
end

local function click_button(button)
   local bar = button.bar
   local accepted = bar.selection_mode == Theme.BUTTON_SELECT_CLICK or bar:select(button.id, not button.active)
   if accepted or button.highlight then
      button.highlight = nil
      request_redraw(bar)
   end
   return accepted
end

-- MUSHclient resolves hotspot callbacks by name in the plugin's Lua state.
ButtonBarHotspots = {
   hover = function(_, hotspot)
      local button = hotspot_buttons[hotspot]
      if button then request_redraw(button.bar) end
   end,
   press = function(flags, hotspot)
      if bit.band(flags, miniwin.hotspot_got_lh_mouse) == 0 then return end
      local button = hotspot_buttons[hotspot]
      if not button then return end
      if click_button(button) and button.bar.on_left_click then
         button.bar.on_left_click(button.id, button.active, button.position)
      end
   end,
   release = function(flags, hotspot)
      if bit.band(flags, miniwin.hotspot_got_rh_mouse) == 0 then return end
      local button = hotspot_buttons[hotspot]
      if not button then return end
      local bar = button.bar
      if button == bar.menu_hotspot then
         button = bar.active
      else
         -- Selecting a wrapped tab can move its hotspot before mouse-up.
         click_button(button)
      end
      if bar.on_right_click then bar.on_right_click(button and button.id, button and button.position) end
   end,
}

return ButtonBar
