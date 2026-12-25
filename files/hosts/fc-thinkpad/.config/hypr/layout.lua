-- Pair-based window placement: side by side on an external monitor, split across
-- laptop workspaces when unplugged. Only affects windows that are open.

local PAIRS = {
  { left = "paseo", right = "brave-origin", external = 1, small_left = 1, small_right = 2 },
  { left = "google-chrome", right = "slack", external = 6, small_left = 6, small_right = 7 },
}

local BY_CLASS = {}
for _, pair in ipairs(PAIRS) do
  BY_CLASS[pair.left] = { pair = pair, side = "left" }
  BY_CLASS[pair.right] = { pair = pair, side = "right" }
end

local function is_internal(monitor)
  return monitor.name:match("^eDP") or monitor.name:match("^LVDS") or monitor.name:match("^DSI")
end

local function external_monitor(gone)
  for _, monitor in ipairs(hl.get_monitors()) do
    if not monitor.is_mirror and monitor.name ~= gone and not is_internal(monitor) then
      return monitor
    end
  end
  return nil
end

local function internal_monitor()
  for _, monitor in ipairs(hl.get_monitors()) do
    if not monitor.is_mirror and is_internal(monitor) then
      return monitor
    end
  end
  return nil
end

local function tiled_windows(class_lower)
  local matches = {}
  for _, w in ipairs(hl.get_windows()) do
    if not w.floating and w.class and w.class:lower() == class_lower
      and w.workspace and not w.workspace.special and w.workspace.id > 0 then
      matches[#matches + 1] = w
    end
  end
  return matches
end

local function move_to(window, workspace_id, follow, monitor_name)
  if not (window.workspace and window.workspace.id == workspace_id) then
    hl.dispatch(hl.dsp.window.move({
      workspace = tostring(workspace_id),
      follow = false,
      window = "address:" .. window.address,
    }))
  end
  if monitor_name then
    local ws = hl.get_workspace(workspace_id)
    if ws and ws.monitor and ws.monitor.name ~= monitor_name then
      hl.dispatch(hl.dsp.workspace.move({ workspace = tostring(workspace_id), monitor = monitor_name }))
    end
  end
  if follow == true then
    hl.dispatch(hl.dsp.focus({ workspace = tostring(workspace_id) }))
  end
end

local function order_pair(pair, target_id)
  local left = tiled_windows(pair.left)[1]
  local right = tiled_windows(pair.right)[1]
  if not (left and right) then
    return
  end
  if not (left.workspace.id == target_id and right.workspace.id == target_id) then
    return
  end

  if left.at.x > right.at.x then
    local prev = hl.get_active_window()
    hl.dispatch(hl.dsp.focus({ window = "address:" .. left.address }))
    hl.dispatch(hl.dsp.window.swap({ direction = "l" }))
    if prev and prev.address ~= left.address and hl.get_window("address:" .. prev.address) then
      hl.dispatch(hl.dsp.focus({ window = "address:" .. prev.address }))
    end
  end
end

local function lowest_occupied_laptop_ws()
  local best = nil
  for _, ws in ipairs(hl.get_workspaces()) do
    if ws and not ws.special and ws.id >= 1 and ws.id <= 10 and (ws.windows or 0) > 0 then
      if not best or ws.id < best.id then
        best = ws
      end
    end
  end
  return best
end

local function arrange(gone)
  local ext = external_monitor(gone)

  if ext then
    local targets = {}
    for _, pair in ipairs(PAIRS) do
      local lefts = tiled_windows(pair.left)
      local rights = tiled_windows(pair.right)
      if #lefts > 0 or #rights > 0 then
        local target = o.workspaces.workspace_id(ext, pair.external)
        for _, w in ipairs(lefts) do move_to(w, target, false, ext.name) end
        for _, w in ipairs(rights) do move_to(w, target, false, ext.name) end
        targets[#targets + 1] = { pair = pair, id = target }
      end
    end

    local laptop = internal_monitor()
    local laptop_active = laptop and laptop.active_workspace
    if laptop and laptop_active and not laptop_active.special and (laptop_active.windows or 0) == 0 then
      local ws = lowest_occupied_laptop_ws()
      if ws then
        laptop:set_workspace({ workspace = ws.name })
      end
    end

    if #targets > 0 then
      hl.timer(function()
        for _, t in ipairs(targets) do
          order_pair(t.pair, t.id)
        end
      end, { type = "oneshot", timeout = 50 })
    end
  else
    for _, pair in ipairs(PAIRS) do
      for _, w in ipairs(tiled_windows(pair.left)) do move_to(w, pair.small_left, false) end
      for _, w in ipairs(tiled_windows(pair.right)) do move_to(w, pair.small_right, false) end
    end

    local active = hl.get_active_workspace()
    if active and not active.special and (active.windows or 0) == 0 then
      local ws = lowest_occupied_laptop_ws()
      hl.dispatch(hl.dsp.focus({ workspace = tostring(ws and ws.id or 1) }))
    end
  end
end

hl.on("window.open", function(window)
  if not (window and window.class) or window.floating then
    return
  end
  local entry = BY_CLASS[window.class:lower()]
  if not entry then
    return
  end

  local pair = entry.pair
  local ext = external_monitor()
  if ext then
    local target = o.workspaces.workspace_id(ext, pair.external)
    move_to(window, target, true, ext.name)
    hl.timer(function()
      order_pair(pair, target)
    end, { type = "oneshot", timeout = 50 })
  else
    local target = entry.side == "left" and pair.small_left or pair.small_right
    move_to(window, target, true)
  end
end)

-- Run after Omarchy's monitor-workspaces.lua finishes reconciling (its remove timer is 1ms).
hl.on("monitor.added", function()
  hl.timer(function() arrange() end, { type = "oneshot", timeout = 100 })
end)

hl.on("monitor.removed", function(monitor)
  local gone = monitor and monitor.name
  hl.timer(function() arrange(gone) end, { type = "oneshot", timeout = 100 })
end)

o.layout = { arrange = arrange }
