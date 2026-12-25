-- Builds a small Mixamo-like GLB (bytes) for the UI harnesses.
-- Armature (scale 0.01, cm units) -> mixamorig: skeleton with Hips, spine,
-- head, arms and legs; legs swing in the sagittal plane, arms in the frontal
-- one, and the hips travel along X. Duration 1 s, 5 keys.
package.path = "./?.lua;" .. package.path
local json = require("pixrig.json")

local F = {}

local function floats(list)
  local t = {}
  for i, v in ipairs(list) do t[i] = string.pack("<f", v) end
  return table.concat(t)
end

local function pad(s, ch)
  while #s % 4 ~= 0 do s = s .. ch end
  return s
end

function F.humanGlb()
  local bin, views, accs = {}, {}, {}
  local size = 0
  local function acc(list, typ, nc, extra)
    local bytes = floats(list)
    views[#views + 1] = { buffer = 0, byteOffset = size, byteLength = #bytes }
    bin[#bin + 1] = bytes
    size = size + #bytes
    local a = { bufferView = #views - 1, componentType = 5126, count = #list // nc, type = typ }
    for k, v in pairs(extra or {}) do a[k] = v end
    accs[#accs + 1] = a
    return #accs - 1
  end

  local nodes, parentOf = {}, {}
  local function add(name, t, parent)
    nodes[#nodes + 1] = { name = "mixamorig:" .. name, translation = t, children = {} }
    local i = #nodes - 1
    if parent then
      table.insert(nodes[parent + 1].children, i)
    end
    return i
  end
  local hips = add("Hips", { 0, 100, 0 })
  local spine = add("Spine", { 0, 10, 0 }, hips)
  local neck = add("Neck", { 0, 30, 0 }, spine)
  local head = add("Head", { 0, 10, 0 }, neck)
  add("HeadTop_End", { 0, 20, 0 }, head)
  local ids = {}
  for _, side in ipairs({ { "Left", 1 }, { "Right", -1 } }) do
    local n, s = side[1], side[2]
    local up = add(n .. "UpLeg", { 10 * s, -5, 0 }, hips)
    local leg = add(n .. "Leg", { 0, -45, 0 }, up)
    local foot = add(n .. "Foot", { 0, -40, 0 }, leg)
    add(n .. "ToeBase", { 0, -5, 12 }, foot)
    local arm = add(n .. "Arm", { 20 * s, 20, 0 }, spine)
    local fore = add(n .. "ForeArm", { 25 * s, 0, 0 }, arm)
    add(n .. "Hand", { 25 * s, 0, 0 }, fore)
    ids[n] = { up = up, arm = arm }
  end
  for _, n in ipairs(nodes) do
    if #n.children == 0 then n.children = nil end
  end
  local root = { name = "Armature", scale = { 0.01, 0.01, 0.01 }, children = { hips } }
  table.insert(nodes, 1, root)
  -- every index above shifts by one because Armature was inserted first
  for _, n in ipairs(nodes) do
    if n.children and n ~= root then
      for i, c in ipairs(n.children) do n.children[i] = c + 1 end
    end
  end
  root.children = { hips + 1 }

  local times = acc({ 0, 0.25, 0.5, 0.75, 1 }, "SCALAR", 1, { min = { 0 }, max = { 1 } })
  local function rotAxis(axis, degs)
    local list = {}
    for _, d in ipairs(degs) do
      local h = math.rad(d) / 2
      local q = { 0, 0, 0, math.cos(h) }
      q[axis] = math.sin(h)
      for _, v in ipairs(q) do list[#list + 1] = v end
    end
    return acc(list, "VEC4", 4)
  end
  local samplers, channels = {}, {}
  local function chan(node, path, outAcc)
    samplers[#samplers + 1] = { input = times, output = outAcc, interpolation = "LINEAR" }
    channels[#channels + 1] = { sampler = #samplers - 1, target = { node = node + 1, path = path } }
  end
  chan(ids.Left.up, "rotation", rotAxis(1, { -30, 0, 30, 0, -30 }))
  chan(ids.Right.up, "rotation", rotAxis(1, { 30, 0, -30, 0, 30 }))
  chan(ids.Left.arm, "rotation", rotAxis(3, { 0, 20, 40, 20, 0 }))
  chan(ids.Right.arm, "rotation", rotAxis(3, { 0, -20, -40, -20, 0 }))
  chan(hips, "translation", acc({ 0, 100, 0, 5, 101, 0, 10, 100, 0, 15, 101, 0, 20, 100, 0 }, "VEC3", 3))

  local joints = {}
  for i = 1, #nodes - 1 do joints[i] = i end
  local js = {
    asset = { version = "2.0" },
    nodes = nodes, skins = { { joints = joints } },
    buffers = { { byteLength = size } }, bufferViews = views, accessors = accs,
    animations = { { name = "Walk", samplers = samplers, channels = channels } },
  }
  local jstr = pad(json.encode(js), " ")
  local b = pad(table.concat(bin), "\0")
  local total = 12 + 8 + #jstr + 8 + #b
  return table.concat({
    string.pack("<I4I4I4", 0x46546C67, 2, total),
    string.pack("<I4I4", #jstr, 0x4E4F534A), jstr,
    string.pack("<I4I4", #b, 0x004E4942), b,
  })
end

return F
