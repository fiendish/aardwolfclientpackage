--[[
This file contains code that that allows many different miniwindow plugins
to maintain the same UI theme, as long as they follow certain guidelines.
We can use this to get a base set of colors, standard display elements,
and title fonts that get used everywhere in order to unify the visual style
and provide a way to customize that style easily.

Steps for use: (also see https://github.com/fiendish/aardwolfclientpackage/wiki/Miniwindow-Color-Themes )
1) Inside your plugins, require this file at the very beginning of your script section.
2) Use variable names as spelled out in lua/mw_themes/Charcoal.lua for colorization within the "Theme." namespace, e.g. Theme.BODY_TEXT etc.
3) Use the shared graphics functions defined below for drawing various elements with the current color theme.
   Some of the functions are not for drawing things. You can ignore them.
4) Four things make a miniwindow fit the theme: The border, the titlebar, the resize widget, and the general colors being used.
   The border, titlebar, resize widget, and 3D boxes all have special draw functions included below. The colors are defined in the theme files.
4) Optional: Make your own themes (clone one of the files in lua/mw_themes and customize your colors).
5) Themed windows handle OnPluginThemeChange and OnPluginRedraw automatically. Other plugins can implement
   OnPluginThemeChange to apply a new theme and OnPluginRedraw to redraw after a layout restore.
   Neither callback needs to return a value. Only a missing callback triggers a plugin reload.
   The theme controller sets Theme.is_reloading before it reloads a plugin for a theme change.
--]]
require "aard_register_z_on_create"
require "checkplugin"
require "movewindow"
local window_snap = require "window_snap"
local events = require "miniwindow_events"
local proxy = require "callback_proxy"

module ("Theme", package.seeall)

function b9315e040989d3f81f4328d6()
   -- used for theme system detection
   return true
end

theme_dir = GetInfo(66).."lua\\mw_themes\\"

function get_theme()
   return theme_file
end

is_reloading = false

function just_reloading()
   is_reloading = true
end

local default_theme = {
   bg_texture_function = false, -- clear the previous theme's optional texture
   LOGO_OPACITY = 0.02,

   PRIMARY_BODY = 0x0c0c0c,
   SECONDARY_BODY = 0x777777,
   BODY_TEXT = 0xe8e8e8,

   CLICKABLE = 0x666666,
   CLICKABLE_HOVER = 0x444444,
   CLICKABLE_HOT = 0x40406b,
   CLICKABLE_TEXT = 0xc8c8c8,
   CLICKABLE_HOVER_TEXT = 0xdddddd,
   CLICKABLE_HOT_TEXT = 0xcfc5df,

   TITLE_PADDING = 2,

   THREE_D_HIGHLIGHT = 0xe8e8e8,

   THREE_D_GRADIENT = miniwin.gradient_vertical,
   THREE_D_GRADIENT_FIRST = 0xcdced1,
   THREE_D_GRADIENT_SECOND = 0x8c8c8c,
   THREE_D_GRADIENT_ONLY_IN_TITLE = false,

   THREE_D_SOFTSHADOW = 0x606060,
   THREE_D_HARDSHADOW = 0x303030,
   THREE_D_SURFACE_DETAIL = 0x050505,

   SCROLL_TRACK_COLOR1 = 0x444444,
   SCROLL_TRACK_COLOR2 = 0x888888,
   VERTICAL_TRACK_BRUSH = miniwin.brush_hatch_forwards_diagonal,

   VERTICAL_BUTTON_PADDING = 15,
   HORIZONTAL_BUTTON_PADDING = 20,
   RESIZER_SIZE = 16,

   DYNAMIC_BUTTON_PADDING = 20  -- deprecated
}

local theme_loaded_handlers = {}

function on_theme_loaded(handler)
   table.insert(theme_loaded_handlers, handler)
end

function load_theme(file)
   local file_loaded, data_from_file = pcall(dofile, theme_dir..file)

   -- init defaults
   for k,v in pairs(default_theme) do
      Theme[k] = v
   end

   if file_loaded then
      if type(data_from_file) == "table" then
         for k,v in pairs(data_from_file) do
            Theme[k] = v
         end
         theme_file = file
      else
         print("Error loading theme file: ", theme_dir..file)
         print("This theme file is invalid. Please delete it and select a different theme.")
         print()
      end
   else
      print("Error loading theme file: ", theme_dir..file)
      print(data_from_file) -- error message
   end
   for _, handler in ipairs(theme_loaded_handlers) do handler() end
end

-- junk files that should not have existed in the first place
local bad_shas = {
   ["default.lua"] = {
      ["d189be39efb49730537c8ada65fbd5382d3e44ad"] = true,
      ["39d9b7fc4d571ac62d1005b52f8da43c4b7827e1"] = true,
      ["774bdd2f098f1c4fe81d9a6b8eb5bfad6bd79c51"] = true,
      ["b7fd919be678f0c7b1c52bea644f183a7b9397f1"] = true,
      ["acc1d615901050b2faa50e1b0497ee30b72f5118"] = true,
      ["ac993b349691eb51e472ca5b1b0ae18a03943bf2"] = true,
      ["0cd5bcca0723a57eabedd08a9cfa6f4ec93ea469"] = true
  },
  ["dark_pony.lua"] = {
      ["d189be39efb49730537c8ada65fbd5382d3e44ad"] = true
  },
   ["Joker.lua"] = {
      ["17fa722746df781326b100744dd790c66721b749"] = true,
      ["b2b83804ce87eb889127658cb80c9d23d76082b4"] = true
  }
}

require "gitsha"
function theme_has_bad_sha(filename)
   return bad_shas[filename] and bad_shas[filename][gitsha(theme_dir..filename)]
end

local theme_controller_ID = "b9315e040989d3f81f4328d6"
local theme_controller_name = "aard_Theme_Controller"

function _load_controller()
   if not GetInfo(119) then
      DoAfterSpecial(0.1, 'Theme._load_controller()', sendto.script)
      return
   end
   if not IsPluginInstalled(theme_controller_ID) then
      local inner_action = [[if not theme_plugin_loading then theme_plugin_loading = true; DoAfterSpecial(0.1, 'require \'checkplugin\'; theme_plugin_loading = nil; do_plugin_check_now(\']]..theme_controller_ID..[[\', \']]..theme_controller_name..[[\')', sendto.scriptafteromit) end]]
      -- run_in_global_space(inner_action)
      local prefix = GetAlphaOption("script_prefix")
      SetAlphaOption("script_prefix", "/")
      Execute("/"..inner_action)
      SetAlphaOption("script_prefix", prefix)
   end
end

function reload_theme()
   dofile(GetInfo(60) .. "aardwolf_colors.lua")
   theme_file = "Charcoal.lua"
   if GetPluginID() == theme_controller_ID then return end
   _load_controller()

   local maybe_theme_file = GetPluginVariable(theme_controller_ID, "theme_file") or theme_file

   if not theme_has_bad_sha(maybe_theme_file) then
      theme_file = maybe_theme_file
   end

   load_theme(theme_file)
end

reload_theme()

-- Replacement for WindowRectOp action 5, which allows for a 3D look while maintaining color theme.
function Draw3DRect (win, left, top, right, bottom, depressed)
   local gradient = (not THREE_D_GRADIENT_ONLY_IN_TITLE or __theme_istitle) and THREE_D_GRADIENT or false
   __theme_istitle = false

   if right > 0 then
      right = right + 1
   end
   if bottom > 0 then
      bottom = bottom + 1
   end

   if gradient and (THREE_D_GRADIENT_FIRST == THREE_D_GRADIENT_SECOND) then
      gradient = false
   end

   if (gradient == 1) or (gradient == 2) or (gradient == 3) then
      WindowGradient(win, left, top, right, bottom,
                THREE_D_GRADIENT_FIRST,
                THREE_D_GRADIENT_SECOND,
                gradient)
   else
      WindowRectOp(win, 2, left, top, right, bottom, THREE_D_GRADIENT_FIRST)
   end

   if not depressed then
      WindowLine(win, left+1, top+1, right, top+1, THREE_D_HIGHLIGHT, 0x0200, 1)
      WindowLine(win, left+1, top+1, left+1, bottom, THREE_D_HIGHLIGHT, 0x0200, 1)

      WindowLine(win, left, bottom-2, right, bottom-2, THREE_D_SOFTSHADOW, 0x0200, 1)
      WindowLine(win, right-2, top, right-2, bottom-2, THREE_D_SOFTSHADOW, 0x0200, 1)

      WindowLine(win, left, bottom-1, right, bottom-1, THREE_D_HARDSHADOW, 0x0200, 1)
      WindowLine(win, right-1, top, right-1, bottom-1, THREE_D_HARDSHADOW, 0x0200, 1)
   else
      WindowLine(win, left, top+1, right, top+1, THREE_D_HARDSHADOW, 0x0200, 1)
      WindowLine(win, left+1, top, left+1, bottom, THREE_D_HARDSHADOW, 0x0200, 1)

      WindowLine(win, left, top, right, top, THREE_D_HARDSHADOW, 0x0200, 1)
      WindowLine(win, left, top, left, bottom, THREE_D_HARDSHADOW, 0x0200, 1)
   end
end

local font_metrics = {}

local function forget_button_font(win, font, ...)
   if type(win) == "userdata" then
      if win:GetWorldID() == GetWorldID() then forget_button_font(font, ...) end
      return
   end
   win = tostring(win)
   if font == nil then
      font_metrics[win] = nil
   elseif font_metrics[win] then
      font_metrics[win][tostring(font)] = nil
   end
end

events.on("WindowFont", forget_button_font)
events.on("WindowDelete", forget_button_font)

local function measure_x_height(win, font, utf8, ascent, x_width)
   local width, height = WindowInfo(win, 3), WindowInfo(win, 4)
   local probe_width = math.max(1, x_width, WindowFontInfo(win, font, 7))
   local baseline = height + ascent

   -- Sample the loaded font in a temporary strip below the existing bitmap.
   local status = WindowResize(win, math.max(width, probe_width), baseline, 0)
   assert(status == error_code.eOK, error_desc[status] or status)
   local ok, x_height = pcall(function()
      local drawn = WindowText(win, font, "x", 0, height, probe_width, baseline, 0xFFFFFF, utf8)
      assert(drawn >= 0, "Could not draw x in the theme button font")
      for y = height, baseline - 1 do
         for x = 0, probe_width - 1 do
            local pixel = WindowGetPixel(win, x, y)
            assert(pixel >= 0, "Could not read a theme button font pixel")
            if pixel ~= 0 then return baseline - y end
         end
      end
      return 0
   end)
   status = WindowResize(win, width, height, 0)
   assert(status == error_code.eOK, error_desc[status] or status)
   if not ok then error(x_height, 0) end
   return x_height
end

local function button_text_bounds(win, font, utf8)
   win, font = tostring(win), tostring(font)
   local fonts = font_metrics[win]
   if not fonts then
      fonts = {}
      font_metrics[win] = fonts
   end
   local bounds = fonts[font]
   if not bounds then
      bounds = {}
      fonts[font] = bounds
   end
   local encoding = utf8 and 2 or 1
   if not bounds[encoding] then
      local ascent = assert(WindowFontInfo(win, font, 2), "Invalid theme button font")
      local descent = WindowFontInfo(win, font, 3)
      local x_width = WindowTextWidth(win, font, "x", utf8)
      assert(x_width >= 0, "Could not measure x in the theme button font")
      local midpoint = ascent - measure_x_height(win, font, utf8, ascent, x_width) / 2
      local height = ascent + descent
      bounds[encoding] = {midpoint, math.max(midpoint, height - midpoint), height}
   end
   return unpack(bounds[encoding])
end

-- For clipped labels, supply the left inset in x_padding and the right inset in right_padding.
function Draw3DTextBox(win, font, left, top, text, utf8, depressed, x_padding, y_padding, width, height,
      bgcolor, textcolor, right_padding, text_width)
   if nil == font then
      font = WindowFontList(win)[1]
   end
   local x_padding = x_padding or 0
   local y_padding = y_padding or 0
   local text = text or ""
   local right
   local bottom
   text_width = text_width or WindowTextWidth(win, font, text, utf8)
   local text_midpoint, text_radius, text_height = button_text_bounds(win, font, utf8)
   if width then
      right = left + width
   else
      right = (left + text_width + (2*x_padding) + 4)
   end
   if height then
      bottom = top + height
   else
      bottom = top + 2 * (text_radius + y_padding) + 3
   end
   if right_padding and right - left < 2 then
      -- Only the outline fits inside a one- or two-pixel button.
      WindowRectOp(win, miniwin.rect_fill, left, top, right + 1, bottom + 1, THREE_D_HIGHLIGHT)
      return right, bottom
   end
   Draw3DRect(win, left, top, right, bottom, depressed)
   if bgcolor and left + 2 < right - 1 then
      WindowRectOp(win, miniwin.rect_fill, left + 2, top + 2, right - 1, bottom - 1, bgcolor)
   end
   local offset = 0
   if depressed then
      offset = 2
   end
   local text_left = math.max(left + 2, (left + right - text_width)/2)
   -- Center inside the bevel, from top + 2 to bottom - 1.
   local text_bottom = bottom - 1
   local text_top = math.max(top, (top + 2 + text_bottom) / 2 - text_midpoint)
   local y_offset = math.min(offset, math.max(0, text_bottom - text_top - text_height))
   local text_right = right - 1
   if right_padding and text_width + 2 * x_padding > right - left + 1 then
      text_left = math.max(text_left, left + x_padding)
      text_right = math.min(text_right, right + 1 - right_padding)
   end
   if not right_padding or (text_left + offset < text_right and text_right > 0 and text_bottom > 0) then
      WindowText(win, font, text, text_left + offset, text_top + y_offset, text_right, text_bottom,
         textcolor or THREE_D_SURFACE_DETAIL, utf8)
   end
   return right, bottom
end

function DrawTextBox(win, font, left, top, text, utf8, outlined, bgcolor, textcolor, x_padding, y_padding, width, height)
   if nil == bgcolor then
      bgcolor = CLICKABLE
   end
   if nil == textcolor then
      textcolor = CLICKABLE_TEXT
   end
   if nil == font then
      font = WindowFontList(win)[1]
   end
   local x_padding = x_padding or 0
   local text = text or ""
   local right
   local text_width = WindowTextWidth(win, font, text, utf8)
   if width then
      right = left + width
   else
      right = left + text_width + (2*x_padding)
   end
   local text_midpoint, text_radius = button_text_bounds(win, font, utf8)
   local bottom = top + (height or 2 * (text_radius + (y_padding or 0)))
   WindowRectOp(win, 2, left, top+1, right+1, bottom+2, bgcolor)
   if outlined then
      WindowRectOp(win, 1, left-1, top, right+2, bottom+3, textcolor)
   end
   local text_left = math.max(left + x_padding , (left + right - text_width)/2)
   local text_top = math.max(top, (top + bottom + 2) / 2 - text_midpoint)
   WindowText(win, font, text, text_left, text_top, right, bottom+2, textcolor, utf8)
   return right, bottom
end

Theme.button_callbacks = {}
Theme.button_metrics = {}
Theme.STYLE_3D = "STYLE_3D"
Theme.STYLE_FLAT = "STYLE_FLAT"
Theme.STYLE_TRANSPARENT = "STYLE_TRANSPARENT"
Theme.STYLE_TAB = "STYLE_TAB"
Theme.BUTTON_SELECT_CLICK = "click"
Theme.BUTTON_SELECT_TOGGLE = "toggle"
Theme.BUTTON_SELECT_MULTITOGGLE = "multitoggle"
Theme.ALIGN_LEFT = "left"
Theme.ALIGN_CENTER = "center"
Theme.ALIGN_RIGHT = "right"
Theme.RESIZER_DEMI = 1
Theme.RESIZER_FULL = 2

local function draw_text_button(button, depressed)
   local win, _, left, top, width, height, style, text, font, utf8, x_padding, y_padding = unpack(button, 1, 12)
   if style == Theme.STYLE_3D then
      return Draw3DTextBox(win, font, left, top, text, utf8, depressed, x_padding, y_padding, width, height)
   end

   local bgcolor, textcolor = CLICKABLE, CLICKABLE_TEXT
   if depressed then
      bgcolor, textcolor = CLICKABLE_TEXT, CLICKABLE
   elseif style == Theme.STYLE_TRANSPARENT and bit.test(WindowInfo(win, 8), miniwin.create_transparent) then
      bgcolor = PRIMARY_BODY
   end
   return DrawTextBox(win, font, left, top, text, utf8, true, bgcolor, textcolor, x_padding, y_padding, width, height)
end

events.on("WindowDelete", function(win, window_id)
   if type(win) == "userdata" then
      if win:GetWorldID() ~= GetWorldID() then return end
      win = window_id
   end
   win = tostring(win)
   for button_id, button in pairs(Theme.button_metrics) do
      if tostring(button[1]) == win then
         Theme.button_metrics[button_id] = nil
         Theme.button_callbacks[button_id] = nil
      end
   end
end)

-- Toggle buttons change state independently on release. The mouse-up callback receives the active state.
function AddButton(win, button_id, font, left, top, text, utf8, x_padding, y_padding, tooltip,
      mousedown_callback, mouseup_callback, width, height, style, selection_mode)
   if selection_mode == nil then selection_mode = Theme.BUTTON_SELECT_CLICK end
   local mode = type(selection_mode) == "string" and selection_mode:lower()
   assert(mode == Theme.BUTTON_SELECT_CLICK or mode == Theme.BUTTON_SELECT_TOGGLE,
      "Unknown button selection mode: " .. tostring(selection_mode))
   if type(win) == "table" then win = win.id end
   x_padding = x_padding or HORIZONTAL_BUTTON_PADDING or DYNAMIC_BUTTON_PADDING
   y_padding = y_padding or VERTICAL_BUTTON_PADDING or DYNAMIC_BUTTON_PADDING

   local toggle = mode == Theme.BUTTON_SELECT_TOGGLE
   local previous = Theme.button_metrics[button_id]
   local same_toggle = toggle and previous and previous.toggle and previous[1] == win
   local button = {
      win, button_id, left, top, width, height, style, text, font, utf8, x_padding, y_padding,
      toggle = toggle,
      active = same_toggle and previous.active or false,
      toggle_on_release = same_toggle and previous.toggle_on_release or nil,
   }
   local right, bottom = draw_text_button(button, button.active)
   local status = WindowMoveHotspot(win, button_id, left, top, right, bottom)
   if status == error_code.eHotspotNotInstalled then
      status = WindowAddHotspot(win, button_id, left, top, right, bottom, nil, nil,
         "Theme.TextButtonMouseDown", "Theme.TextButtonMouseCancel", "Theme.TextButtonMouseUp", tooltip, 1, 0)
   end
   if status ~= error_code.eOK then error(error_desc[status] or status) end
   Theme.button_metrics[button_id] = button
   Theme.button_callbacks[button_id] = {mousedown_callback = mousedown_callback, mouseup_callback = mouseup_callback}
   return right, bottom
end

function unpack_hotspot_metrics(hotspot_id)
   return unpack(Theme.button_metrics[hotspot_id], 1, 12)
end

function Add3DTextButton(win, button_id, font, left, top, text, utf8, x_padding, y_padding, tooltip,
      mousedown_callback, mouseup_callback, width, height, selection_mode)
   return AddButton(win, button_id, font, left, top, text, utf8, x_padding, y_padding, tooltip,
      mousedown_callback, mouseup_callback, width, height, Theme.STYLE_3D, selection_mode)
end

function TextButtonMouseDown(flags, hotspot_id)
   local pressed = Theme.button_metrics[hotspot_id]
   pressed.toggle_on_release = nil
   local callback = Theme.button_callbacks[hotspot_id].mousedown_callback
   if callback and callback(flags, hotspot_id) then return end

   local button = Theme.button_metrics[hotspot_id]
   -- Removing the hotspot cancels the press, even if the callback reuses its ID.
   if not button or (button ~= pressed and WindowInfo(button[1], 20) ~= hotspot_id) then return end
   if button.toggle and bit.band(flags, miniwin.hotspot_got_lh_mouse + miniwin.hotspot_got_rh_mouse) ~= 0 then
      button.toggle_on_release = true
   end
   draw_text_button(button, true)
   BufferedRepaint()
end

function TextButtonMouseUp(flags, hotspot_id)
   local button = Theme.button_metrics[hotspot_id]
   if button.toggle_on_release then
      button.active = not button.active
      button.toggle_on_release = nil
   end
   draw_text_button(button, button.active)
   local callback = Theme.button_callbacks[hotspot_id].mouseup_callback
   if callback then
      if button.toggle then
         callback(flags, hotspot_id, button.active)
      else
         callback(flags, hotspot_id)
      end
   end
   BufferedRepaint()
end

function TextButtonMouseCancel(flags, hotspot_id)
   local button = Theme.button_metrics[hotspot_id]
   button.toggle_on_release = nil
   draw_text_button(button, button.active)
   BufferedRepaint()
end

local resize_windows = {}
local resize_drags = {}
local resize_callbacks = {}

local function pack(...) return {n = select("#", ...), ...} end

local resize_position

local function resize_window_info(previous, ...)
   if resize_position then
      local id, info, world_info = ...
      if type(id) == "userdata" and id:GetWorldID() == GetWorldID() then
         id, info = info, world_info
      end
      if id == resize_position.win then
         if info == 17 then return resize_position.x end
         if info == 18 then return resize_position.y end
      end
   end
   return previous(...)
end

proxy.wrap("WindowInfo", resize_window_info)

local function call_at_resize_position(win, x, y, callback, ...)
   local previous = resize_position
   resize_position = {win = win, x = x, y = y}
   local args = pack(...)
   local ok, result = xpcall(function()
      return pack(callback(unpack(args, 1, args.n)))
   end, debug.traceback)
   resize_position = previous
   if not ok then error(result, 0) end
   return unpack(result, 1, result.n)
end

local function wrap_resize_callback(path, kind)
   if not path or path == "" then return end
   local parent = _G
   local name
   for part in path:gmatch("[^%.]+") do
      assert(part:match("^[%a_][%w_]*$"), "Invalid resize callback: " .. path)
      if name then parent = assert(parent[name], "Missing resize callback: " .. path) end
      name = part
   end
   local current = assert(parent[name], "Missing resize callback: " .. path)
   local previous = resize_callbacks[path]
   if previous and current == previous.wrapper then return end
   assert(type(current) == "function", "Resize callback is not a function: " .. path)

   local function wrapper(flags, hotspot_id, ...)
      local win = resize_windows[hotspot_id]
      if not win then return current(flags, hotspot_id, ...) end
      if kind == "down" then
         local x, y = window_snap.mouse_down_position(win)
         return call_at_resize_position(win, x, y, function(...)
            local results = pack(current(...))
            resize_drags[hotspot_id] = window_snap.begin_resize(win)
            return unpack(results, 1, results.n)
         end, flags, hotspot_id, ...)
      end
      if kind == "up" then
         local drag = resize_drags[hotspot_id]
         resize_drags[hotspot_id] = nil
         if drag then window_snap.finish_feedback() end
         return current(flags, hotspot_id, ...)
      end

      local drag = resize_drags[hotspot_id]
      if not drag then return current(flags, hotspot_id, ...) end
      local raw_x, raw_y = WindowInfo(win, 17), WindowInfo(win, 18)
      local mwi = _G["mw_" .. win .. "_movewindow_info"]
      local x, y, selection = window_snap.resize_coordinates(drag, raw_x, raw_y, nil, nil,
         mwi and mwi.window_friends)
      window_snap.show_feedback(selection)
      if x == raw_x and y == raw_y then return current(flags, hotspot_id, ...) end

      -- Supply the snapped coordinates only while the callback runs.
      return call_at_resize_position(win, x, y, current, flags, hotspot_id, ...)
   end
   resize_callbacks[path] = {wrapper = wrapper}
   parent[name] = wrapper
end

function AddResizeTag(win, type, x1, y1, mousedown_callback, dragmove_callback, dragrelease_callback, callback_handles_snap)
   local x1, y1 = DrawResizeTag(win, type, x1, y1)
   AddResizeHotspot(win, x1, y1, mousedown_callback, dragmove_callback, dragrelease_callback, callback_handles_snap)
   return x1, y1
end

function AddResizeHotspot(win, x1, y1, mousedown_callback, dragmove_callback, dragrelease_callback, callback_handles_snap)
   -- Add handler hotspots
   local hs = win.."_resize"
   -- Callbacks that consume snapped coordinates directly do not need this adapter.
   if not callback_handles_snap and _G ["mw_" .. win .. "_movewindow_info"] then
      resize_windows[hs] = win
      wrap_resize_callback(mousedown_callback, "down")
      wrap_resize_callback(dragmove_callback, "move")
      wrap_resize_callback(dragrelease_callback, "up")
   end
   if WindowMoveHotspot(win, hs, x1, y1, 0, 0) ~= 0 then
      WindowAddHotspot(win, hs, x1, y1, 0, 0, nil, nil, mousedown_callback, nil, nil, "", 6, 0)
      WindowDragHandler(win, hs, dragmove_callback, dragrelease_callback, 0)
   end
end

function DrawResizeTag(win, type, x1, y1)
   local x2, y2
   if not (x1 and y1) then
      x2 = WindowInfo(win, 3) - 3
      y2 = WindowInfo(win, 4) - 3
      x1 = x2 - RESIZER_SIZE + 1
      y1 = y2 - RESIZER_SIZE + 1
   else
      x2 = x1 + RESIZER_SIZE
      y2 = y1 + RESIZER_SIZE
   end

   local m = 2
   local n = 2
   if (type == Theme.RESIZER_FULL) or (type == "full") then
      Draw3DRect(win, x1, y1, x2, y2, false)
      while (x1+m < x2 and y1+n+1 < y2) do
         WindowLine(win, x1+m-1, y2-2, x2-1, y1+n-2, THREE_D_HIGHLIGHT, 0, 1)
         WindowLine(win, x1+m, y2-2, x2-1, y1+n-1, THREE_D_HARDSHADOW, 0, 1)
         WindowLine(win, x1+m+1, y2-2, x2-1, y1+n, THREE_D_GRADIENT_FIRST, 0, 1)
         m = m+3
         n = n+3
      end
      WindowSetPixel(win, x2-2, y2-2, THREE_D_HIGHLIGHT)
   else
      while (x1+m < x2 and y1+n+1 < y2) do
         WindowLine(win, x1+m, y2-1, x2, y1+n-1, THREE_D_HIGHLIGHT, 0, 1)
         WindowLine(win, x1+m+1, y2-1, x2, y1+n, THREE_D_HARDSHADOW, 0, 1)
         WindowLine(win, x1+m+2, y2-1, x2, y1+n+1, THREE_D_GRADIENT_FIRST, 0, 1)
         m = m+3
         n = n+3
      end
      WindowLine(win, x1, y2, x2, y2, THREE_D_HARDSHADOW, 0, 1)
      WindowLine(win, x2, y1, x2, y2+1, THREE_D_HARDSHADOW, 0, 1)
      WindowSetPixel(win, x2-1, y2-1, THREE_D_HIGHLIGHT)
   end
   return x1, y1
end

function TextHeight(win, font)
   return WindowFontInfo(win, font, 1)
end

-- title_alignment can be Theme.ALIGN_LEFT, Theme.ALIGN_RIGHT, or Theme.ALIGN_CENTER (the default)
function DressWindow(win, font, title, title_alignment, title_leftpadding, drag_cursor, drag_tooltip)
   local l, t, r, b = DrawBorder(win)

   local handler_bottom = 0
   if title and ((type(title) == "string") or (#title > 0)) then
      t = DrawTitleBar(win, font, title, title_alignment, title_leftpadding)
      handler_bottom = t
   end

   AddDragHotspot(win, handler_bottom, drag_cursor, drag_tooltip)
   return l, t, r, b
end

function AddDragHotspot(win, handler_bottom, drag_cursor, drag_tooltip)
   if WindowMoveHotspot(win, "zz_mw_" .. win .. "_movewindow_hotspot", 0, 0, 0, handler_bottom) ~= 0 then
      movewindow.add_drag_handler(win, 0, 0, 0, handler_bottom, drag_cursor, drag_tooltip)
   end
end

function BodyMetrics(win, font, title_line_height, num_title_lines)
   local l, t, r, b = BorderMetrics(win)
   if (num_title_lines > 0) and (title_line_height ~= nil) then
      t = (2*TITLE_PADDING) + (title_line_height * num_title_lines) + 2
   end
   return l, t, r, b
end

function DrawTitleBar(win, font, title, title_alignment, title_leftpadding, utf8)
   local title_lines = ToMultilineStyles(title, Theme.THREE_D_SURFACE_DETAIL, nil, true, true)
   local title_line_height = WindowFontInfo(win, font, 1)
   local l, t, r, b = BodyMetrics(win, font, title_line_height, #title_lines)

   __theme_istitle = true
   Draw3DRect(win, -1, -1, WindowInfo(win, 3)-1, t-1, false)

   if (title_line_height ~= nil) then
      local first_color = nil
      local txt = nil
      for i,styles in ipairs(title_lines) do
         local text_width = StylesWidth (win, font, nil, styles, false, utf8)

         title_leftpadding = title_leftpadding or 0
         local text_left = math.max(TITLE_PADDING + l + title_leftpadding, (WindowInfo(win, 3) - text_width) / 2)  -- default text align center
         if title_alignment == Theme.ALIGN_LEFT then
            text_left = TITLE_PADDING + l + title_leftpadding
         elseif title_alignment == Theme.ALIGN_RIGHT then
            text_left = WindowInfo(win, 3) - text_width - TITLE_PADDING
         end
         local text_right = WindowInfo(win, 3) - TITLE_PADDING

         local text_top = (title_line_height * (i-1)) + TITLE_PADDING
         WindowTextFromStyles(win, font, styles, text_left, text_top, text_right, t-1, utf8)
      end
   end
   return t
end

function BorderMetrics(win)
   return 2, 2, WindowInfo(win, 3)-3, WindowInfo(win, 4)-3
end

function DrawBorder(win)
   WindowRectOp(win, 1, 0, 0, 0, 0, THREE_D_HIGHLIGHT)
   WindowRectOp(win, 1, 1, 1, -1, -1, THREE_D_SOFTSHADOW)
   return BorderMetrics(win)
end

function OutlinedText(win, font, text, startx, starty, endx, endy, color, outline_color, utf8, thickness)
   if thickness == nil then
      thickness = 1
   end
   if outline_color == nil then
      outline_color = THREE_D_HARDSHADOW
   end
   local right = nil
   for xi = -thickness,thickness do
      for yi = -thickness,thickness do
         right = WindowText(win, font, text, startx+xi, starty+yi, endx+1, endy+1, outline_color, utf8)
      end
   end
   -- local right = WindowText(win, font, text, startx+1, starty+1, endx, endy, outline_color, utf8)
   WindowText(win, font, text, startx, starty, endx, endy, color, utf8)
   return right
end

function WindowTextFromStyles(win, font, styles, left, top, right, bottom, utf8)
   for i,v in ipairs(styles) do
      left = left + WindowText(win, font, v.text, left, top, right, bottom, v.textcolour or BODY_TEXT, utf8)
   end
   return left
end

-- text with a black outline
function OutlinedTextFromStyles(win, font, styles, startx, starty, endx, endy, outline_color, utf8, thickness)
   if thickness == nil then
      thickness = 1
   end
   if outline_color == nil then
      outline_color = THREE_D_HARDSHADOW
   end
   local text = strip_colours_from_styles(styles)
   local right = nil
   for xi = -thickness,thickness do
      for yi = -thickness,thickness do
         right = WindowText(win, font, text, startx+xi, starty+yi, endx+1, endy+1, outline_color, utf8)
      end
   end
   WindowTextFromStyles(win, font, styles, startx, starty, endx, endy, utf8)
   return right
end

-- Based on mw.lua's popup function, but with theme colors
function Popup(win,   -- window name to use
   font_id,           -- font to use for each body line
   info,              -- table of lines to show (plain text or styles)
   left, top,         -- preferred location
   stay_left_of,      -- guidance for keeping the popup visible
   stay_right_of,     -- guidance for keeping the popup visible
   stay_above, stay_below) -- optional vertical limits if neither side fits

   local BORDER_WIDTH = 2

   assert(WindowInfo (win, 1), "Window " .. win .. " must already exist")
   assert(WindowFontInfo (win, font_id, 1), "No font " .. font_id .. " in " .. win)

   local font_height = WindowFontInfo (win, font_id, 1)
   local font_leading = WindowFontInfo (win, font_id, 4) + WindowFontInfo (win, font_id, 5)

   -- find text width - minus colour codes
   local infowidth = 0
   local infoheight = 0

   -- calculate remaining width and height
   for _, v in ipairs (info) do
      if type(v) == "table" then
         txt = strip_colours_from_styles(v)
      else
         txt = strip_colours(v)
      end
      infowidth  = math.max (infowidth, WindowTextWidth (win, font_id, txt))
      infoheight = infoheight + font_height
   end -- for

   infowidth = infowidth + (2 * BORDER_WIDTH) +    -- leave room for border
      WindowFontInfo (win, font_id, 6)  -- one character width extra

   infoheight = infoheight + (2 * BORDER_WIDTH) +  -- leave room for border
      font_leading +                    -- plus leading below bottom line,
      10                                -- and 5 pixels top and bottom

   -- if align_right then
   --    left = left - infowidth
   -- end -- if align_right

   -- if align_bottom then
   --    top = top - infoheight
   -- end -- if align_bottom

   top = math.min(top, GetInfo(280) - infoheight)
   top = math.max(0, top)
   if left < stay_left_of then
      if left+infowidth > stay_left_of then
         left = stay_left_of - infowidth
      end
      if left < 0 then
         left = stay_right_of
      end
   else
      if left < stay_right_of then
         left = stay_right_of
      end
      if (left + infowidth) > GetInfo(281) then
         left = stay_left_of - infowidth
      end
   end
   if stay_above and stay_below and (left < 0 or left + infowidth > GetInfo(281)) then
      left = math.max(0, math.min(stay_left_of, GetInfo(281) - infowidth))
      if stay_below + infoheight <= GetInfo(280) then
         top = stay_below
      else
         top = math.max(0, stay_above - infoheight)
      end
   end
   WindowCreate(win,
      left, top,    -- where
      infowidth,    -- width  (gap of 5 pixels per side)
      infoheight,   -- height
      miniwin.pos_top_left,  -- position mode: can't be 0 to 3
      miniwin.create_absolute_location + miniwin.create_transparent,
      SECONDARY_BODY)

   WindowCircleOp(win, miniwin.circle_round_rectangle,
      BORDER_WIDTH, BORDER_WIDTH, -BORDER_WIDTH, -BORDER_WIDTH,  -- border inset
      THREE_D_HIGHLIGHT, miniwin.pen_solid, BORDER_WIDTH,  -- line
      PRIMARY_BODY, miniwin.brush_solid,          -- fill
      5, 5)  -- diameter of ellipse

   local x = BORDER_WIDTH + WindowFontInfo (win, font_id, 6) / 2    -- start 1/2 character in
   local y = BORDER_WIDTH + 5          -- skip border, and leave 5 pixel gap

   -- show each line
   for _, line in ipairs(info) do
      if type(line) == "string" then
         WindowText(win, font_id, line, x, y, 0, 0, BODY_TEXT)
      else
         WindowTextFromStyles(win, font_id, line, x, y, 0, 0)
      end

      y = y + font_height
   end -- for

   -- display popup window
   WindowShow(win, true)
end -- popup
