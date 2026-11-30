-- Top and bottom sit outside ordinary windows. Topmost and bottommost sit beyond them.
local orders = {
   topmost = 2147483647,
   top = 2147483646,
   bottom = -2147483647,
   bottommost = -2147483648,
}

local placements = {}
for placement, order in pairs(orders) do
   placements[order] = placement
end

local z_order = {}

function z_order.set(win, placement)
   local order = assert(orders[placement], "Unknown miniwindow placement")
   local status = WindowSetZOrder(win, order)
   assert(status == 0, "Cannot set miniwindow order for " .. win .. ": " .. status)
end

function z_order.placement(order)
   return placements[order]
end

return z_order
