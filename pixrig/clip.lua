-- Intermediate clip model for the 3D animation import (PB-070).
-- Pure Lua (no Aseprite API).
--
-- A clip is a skeleton animation resampled at a fixed fps, with the position of
-- every joint in WORLD space for every frame:
--   clip = {
--     name, fps, frames, duration,
--     joints = { { name, rawName, node, parent } },   -- parent: joint index, 0 = none
--     world  = { [frame] = { [joint] = { x, y, z } } },
--     rest   = { [joint] = { x, y, z } },              -- node rest pose (bind pose)
--     height, heightMethod, truncated, byName,
--   }
-- Positions are divided by the character's height, so the character is 1.0
-- tall whatever the units or the armature scale in the file (Mixamo -> Blender
-- often leaves 0.01 / 100 scales on the armature object; the full 4x4 forward
-- kinematics over the whole node chain absorbs them).

local Glb = require("pixrig.glb")
local V = require("pixrig.vmath")

local Clip = {}

Clip.MAX_FRAMES = 5000

-- Names ----------------------------------------------------------------------

-- "mixamorig:LeftArm", "mixamorig1:LeftArm", "mixamorig_LeftArm" -> "LeftArm".
function Clip.cleanName(name)
  local n = name:gsub("^[Mm][Ii][Xx][Aa][Mm][Oo][Rr][Ii][Gg]%d*[:_%.%-]?", "")
  if n == "" then return name end
  return n
end

-- Sampling -------------------------------------------------------------------

-- Value of an animation channel at time t, as a table of ch.nc numbers.
-- LINEAR: lerp (slerp for rotation). STEP: previous key. CUBICSPLINE: the
-- glTF Hermite spline (rotations are re-normalised).
function Clip.sample(ch, t)
  local times, vals, nc = ch.times, ch.values, ch.nc
  local n = #times
  local cubic = ch.interp == "CUBICSPLINE"

  local function key(i)                     -- value of key i
    local o = cubic and ((i - 1) * 3 + 1) * nc or (i - 1) * nc
    local r = {}
    for k = 1, nc do r[k] = vals[o + k] end
    return r
  end

  if t <= times[1] then return key(1) end
  if t >= times[n] then return key(n) end

  local lo, hi = 1, n                       -- times[lo] <= t < times[hi]
  while hi - lo > 1 do
    local mid = (lo + hi) // 2
    if times[mid] <= t then lo = mid else hi = mid end
  end
  local dt = times[hi] - times[lo]
  if dt <= 0 or ch.interp == "STEP" then return key(lo) end
  local u = (t - times[lo]) / dt

  if cubic then
    local u2, u3 = u * u, u * u * u
    local h00, h10, h01, h11 = 2 * u3 - 3 * u2 + 1, u3 - 2 * u2 + u, -2 * u3 + 3 * u2, u3 - u2
    local o0, o1 = (lo - 1) * 3 * nc, (hi - 1) * 3 * nc
    local r = {}
    for k = 1, nc do
      local v0, b0 = vals[o0 + nc + k], vals[o0 + 2 * nc + k]      -- value, out-tangent of lo
      local a1, v1 = vals[o1 + k], vals[o1 + nc + k]               -- in-tangent, value of hi
      r[k] = h00 * v0 + h10 * dt * b0 + h01 * v1 + h11 * dt * a1
    end
    if ch.path == "rotation" then r = V.quatNormalize(r) end
    return r
  end

  local a, b = key(lo), key(hi)
  if ch.path == "rotation" then return V.quatSlerp(a, b, u) end
  local r = {}
  for k = 1, nc do r[k] = a[k] + (b[k] - a[k]) * u end
  return r
end

-- Character height ------------------------------------------------------------

local function squash(name)
  return (name:lower():gsub("[^%w]", ""))
end

local function dist(a, b)
  return math.sqrt((a[1] - b[1]) ^ 2 + (a[2] - b[2]) ^ 2 + (a[3] - b[3]) ^ 2)
end

-- Height of the character from one pose: distance from the head (HeadTop_End,
-- else Head) to the farthest foot/toe joint. Without such joints it falls back
-- to the vertical extent of all joints. Returns height (>0), method.
function Clip.measureHeight(joints, pos)
  local head, headRank = nil, 0
  local feet = {}
  for i, j in ipairs(joints) do
    local sq = squash(j.name)
    if sq == "headtopend" and headRank < 2 then head, headRank = pos[i], 2
    elseif sq == "head" and headRank < 1 then head, headRank = pos[i], 1 end
    if sq:find("foot", 1, true) or sq:find("toe", 1, true) then feet[#feet + 1] = pos[i] end
  end
  if head and #feet > 0 then
    local best = 0
    for _, f in ipairs(feet) do
      local d = dist(head, f)
      if d > best then best = d end
    end
    if best > 1e-9 then return best, "head-foot" end
  end
  local lo, hi = math.huge, -math.huge
  for i = 1, #joints do
    local y = pos[i][2]
    if y < lo then lo = y end
    if y > hi then hi = y end
  end
  if hi - lo > 1e-9 then return hi - lo, "bbox" end
  return 1, "none"
end

-- Build ----------------------------------------------------------------------

-- doc: result of Glb.parse; animIndex: Glb animation index (1-based).
-- opts.fps (default 30, 1..240), opts.maxFrames (default Clip.MAX_FRAMES),
-- opts.heightFrom = "first" (default, first frame) | "rest" (node rest pose).
-- Returns clip, or nil, message.
function Clip.build(doc, animIndex, opts)
  opts = opts or {}
  local fps = math.max(1, math.min(240, opts.fps or 30))
  local maxFrames = opts.maxFrames or Clip.MAX_FRAMES

  local nodes, nerr = Glb.nodes(doc)
  if not nodes then return nil, nerr end
  local anim, aerr = Glb.loadAnimation(doc, animIndex)
  if not anim then return nil, aerr end

  local chans = {}                          -- node -> { translation=, rotation=, scale= }
  for _, ch in ipairs(anim.channels) do
    chans[ch.node] = chans[ch.node] or {}
    chans[ch.node][ch.path] = ch
  end

  -- Joints: the largest skin, or (without skins) every animated node.
  local isJoint = {}
  local skin = Glb.mainSkin(doc)
  if skin then
    for _, n in ipairs(skin.joints) do
      if nodes[n] then isJoint[n] = true end
    end
  else
    for n in pairs(chans) do isJoint[n] = true end
  end
  if next(isJoint) == nil then return nil, "No skeleton joints found in this file." end
  local moved = false
  for n in pairs(isJoint) do
    if chans[n] then moved = true break end
  end
  if not moved then
    return nil, "This animation does not move any joint of the skeleton."
  end

  -- Every joint plus all of its ancestors (the armature object may carry a
  -- scale / rotation), ordered parents-first.
  local needed, order = {}, {}
  local function visit(n)
    if needed[n] then return end
    local p = nodes[n].parent
    if p then visit(p) end
    needed[n] = true
    order[#order + 1] = n
  end
  for n = 1, #nodes do
    if isJoint[n] then visit(n) end
  end

  local jointOf, joints = {}, {}
  local used = {}
  for _, n in ipairs(order) do
    if isJoint[n] then
      local raw = nodes[n].name
      local nm = Clip.cleanName(raw)
      if used[nm] then
        local k = 2
        while used[nm .. "_" .. k] do k = k + 1 end
        nm = nm .. "_" .. k
      end
      used[nm] = true
      joints[#joints + 1] = { name = nm, rawName = raw, node = n, parent = 0 }
      jointOf[n] = #joints
    end
  end
  for _, j in ipairs(joints) do
    local p = nodes[j.node].parent
    while p do
      if jointOf[p] then j.parent = jointOf[p] break end
      p = nodes[p].parent
    end
  end

  local restLocal = {}
  for _, n in ipairs(order) do
    local nd = nodes[n]
    restLocal[n] = V.mat4FromTRS(nd.t, nd.r, nd.s)
  end

  -- World positions of all joints; t == nil gives the rest pose.
  local function pass(t)
    local world, pos = {}, {}
    for _, n in ipairs(order) do
      local lm = restLocal[n]
      local c = t and chans[n]
      if c then
        local nd = nodes[n]
        local tr = c.translation and Clip.sample(c.translation, t) or nd.t
        local ro = c.rotation and Clip.sample(c.rotation, t) or nd.r
        local sc = c.scale and Clip.sample(c.scale, t) or nd.s
        lm = V.mat4FromTRS(tr, ro, sc)
      end
      local p = nodes[n].parent
      local m = p and V.mat4Mul(world[p], lm) or lm
      world[n] = m
      local ji = jointOf[n]
      if ji then
        local x, y, z = m[13], m[14], m[15]
        pos[ji] = { x, y, z }
      end
    end
    return pos
  end

  -- Frames: resample the whole animation at `fps`.
  local t0, t1 = anim.tmin, anim.tmax
  local nframes = math.floor((t1 - t0) * fps + 1e-6) + 1
  local truncated = false
  if nframes > maxFrames then nframes, truncated = maxFrames, true end
  if nframes < 1 then nframes = 1 end

  local world = {}
  for f = 1, nframes do world[f] = pass(t0 + (f - 1) / fps) end
  local rest = pass(nil)

  -- Normalise size: the character becomes 1.0 tall.
  local height, method
  if opts.heightFrom == "rest" then
    height, method = Clip.measureHeight(joints, rest)
  else
    height, method = Clip.measureHeight(joints, world[1])
  end
  local inv = 1 / height
  local function scale(p) p[1], p[2], p[3] = p[1] * inv, p[2] * inv, p[3] * inv end
  for f = 1, nframes do
    for ji = 1, #joints do scale(world[f][ji]) end
  end
  for ji = 1, #joints do scale(rest[ji]) end

  local byName = {}
  for i, j in ipairs(joints) do byName[j.name] = i end

  return {
    name = anim.name, fps = fps, frames = nframes, duration = t1 - t0,
    joints = joints, world = world, rest = rest,
    height = height, heightMethod = method, truncated = truncated, byName = byName,
  }
end

return Clip
