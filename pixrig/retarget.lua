-- Projection and retargeting of a 3D clip onto a 2D rig (PB-070).
-- Pure Lua, no Aseprite API.
--
-- CAMERA (angles in degrees, orthographic). World space is glTF's: Y up, the
-- character faces +Z, and its left side is +X. Points are rotated by
-- Yaw -> Pitch -> Roll, then the screen is x = x, y = -y (2D y points down).
--   yaw   rotation about the vertical axis. 0 = Front (the character faces the
--         viewer), +90 = Right profile (the character faces screen-right and
--         shows its right side), -90 = Left profile (faces screen-left, shows
--         its left side), +-180 = Back. Positive yaw turns the character
--         counter-clockwise seen from above.
--   pitch positive = the camera looks from above (the head tilts toward the
--         viewer), negative = from below.
--         keepHeight (v0.9.7): the vertical axis keeps its length (y' = y - z*sin(pitch),
--         an oblique, pixel-art style view) instead of being squashed by cos(pitch).
--         Bones of the 2D rig have a fixed length and take only a direction, so a
--         squashed projection exaggerates every swing angle (26.6 deg at pitch 0
--         becomes 45 deg at pitch 60). Depth still shifts things up/down.
--   roll  positive = the picture turns counter-clockwise on the screen.
--   flip  mirrors the picture horizontally (after the rotations).
--   scale pixels per character height (the clip is normalised to height 1).
-- Depth `z` is returned too; larger z = closer to the viewer. It is not used by
-- the retarget itself yet (kept for layer ordering in a later version).

local R = {}

local rad, deg, sin, cos, atan = math.rad, math.deg, math.sin, math.cos, math.atan
local EPS = 1e-5            -- projected bone shorter than this (in character heights) has no direction

local function fk(n) return string.format("%d", n) end
local function wrap180(a) return (a + 180) % 360 - 180 end
local function squash(s) return (s:lower():gsub("[^%w]", "")) end

-- Camera / projection --------------------------------------------------------

function R.defaultCamera()
  return { yaw = 0, pitch = 0, roll = 0, flip = false, scale = 64, keepHeight = true }
end

-- True when the walk runs mostly along the viewing axis (front or back view):
-- angles alone cannot show the stride there.
function R.isFrontBack(yaw)
  local a = math.abs(((yaw or 0) + 180) % 360 - 180)
  return a < 20 or a > 160
end

-- Label for the Yaw slider ("Front", "Right profile", "Back", "Left profile").
function R.yawLabel(yaw)
  yaw = wrap180(yaw or 0)
  if math.abs(yaw) < 45 then return "Front" end
  if math.abs(yaw) >= 135 then return "Back" end
  return (yaw > 0) and "Right profile" or "Left profile"
end

-- World point -> screen x, y (pixels, y down) and depth z.
function R.project(cam, x, y, z)
  local ya, pi, ro = rad(cam.yaw or 0), rad(cam.pitch or 0), rad(cam.roll or 0)
  local cy, sy = cos(ya), sin(ya)
  x, z = x * cy + z * sy, -x * sy + z * cy                 -- yaw about Y
  local cp, sp = cos(pi), sin(pi)
  if cam.keepHeight then
    y, z = y - z * sp, y * sp + z * cp                     -- oblique: height keeps its length
  else
    y, z = y * cp - z * sp, y * sp + z * cp                -- pitch about X
  end
  local cr, sr = cos(ro), sin(ro)
  x, y = x * cr - y * sr, x * sr + y * cr                  -- roll about the view axis
  if cam.flip then x = -x end
  local k = cam.scale or 1
  return x * k, -y * k, z * k
end

-- Projected joints of one frame (or of the rest pose with frame = nil):
-- { [joint] = { x, y, z } } in pixels (clip units * cam.scale).
function R.projectFrame(cam, clip, frame)
  local src = frame and clip.world[frame] or clip.rest
  local out = {}
  for i, p in ipairs(src) do
    local x, y, z = R.project(cam, p[1], p[2], p[3])
    out[i] = { x, y, z }
  end
  return out
end

-- Height in pixels of the rig's skeleton (vertical extent of bone ends), for
-- "Fit to rig height".
function R.fitScale(rig)
  local lo, hi = math.huge, -math.huge
  for _, b in ipairs(rig.bones) do
    if b.group ~= 0 then
      lo = math.min(lo, b.ay, b.by)
      hi = math.max(hi, b.ay, b.by)
    end
  end
  if hi - lo < 1 then return 64 end
  return hi - lo
end

-- Automatic bone mapping --------------------------------------------------------

-- Rig bone base name (side removed, letters only, lower case) -> candidate
-- (head joint, tail joint) pairs in Mixamo names, the first pair present in the
-- clip wins. `sided` pairs get "Left"/"Right" in front of both names.
local SPEC = {}
local function spec(names, sided, pairs_)
  for _, n in ipairs(names) do SPEC[n] = { sided = sided, pairs = pairs_ } end
end
spec({ "hips", "pelvis" }, false, { { "Hips", "Spine" } })
spec({ "spine" }, false, { { "Spine", "Spine1" } })
spec({ "spine1" }, false, { { "Spine1", "Spine2" } })
spec({ "spine2" }, false, { { "Spine2", "Neck" } })
spec({ "chest", "torso" }, false, { { "Spine", "Neck" } })
spec({ "neck" }, false, { { "Neck", "Head" } })
spec({ "head" }, false, { { "Head", "HeadTop_End" }, { "Neck", "Head" } })
spec({ "shoulder", "clavicle" }, true, { { "Shoulder", "Arm" } })
spec({ "upperarm", "arm" }, true, { { "Arm", "ForeArm" } })
spec({ "forearm", "lowerarm", "elbow" }, true, { { "ForeArm", "Hand" } })
spec({ "hand", "wrist" }, true, { { "Hand", "HandMiddle1" }, { "Hand", "HandIndex1" }, { "ForeArm", "Hand" } })
spec({ "thigh", "upleg", "upperleg" }, true, { { "UpLeg", "Leg" } })
spec({ "shin", "calf", "lowerleg" }, true, { { "Leg", "Foot" } })
spec({ "foot", "ankle" }, true, { { "Foot", "ToeBase" } })
spec({ "toe", "toes" }, true, { { "ToeBase", "Toe_End" } })

-- "upper_arm_L" -> "upper_arm", "L";  "LeftHand" -> "Hand", "L";  "spine" -> "spine", nil
local function parseSide(name)
  local b, t = name:match("^(.-)[_%.%-%s]([LlRr])$")
  if b and b ~= "" then return b, t:upper() end
  t, b = name:match("^([LlRr])[_%.%-%s](.+)$")
  if t then return b, t:upper() end
  local lower = name:lower()
  for _, tok in ipairs({ { "left", "L" }, { "right", "R" } }) do
    local n = #tok[1]
    if #lower > n and lower:sub(-n) == tok[1] then
      return (name:sub(1, #name - n):gsub("[_%.%-%s]+$", "")), tok[2]
    end
    if #lower > n and lower:sub(1, n) == tok[1] then
      return (name:sub(n + 1):gsub("^[_%.%-%s]+", "")), tok[2]
    end
  end
  return name, nil
end

-- Returns mapping, report.
--   mapping[boneId] = { head = jointName, tail = jointName }   ("" when unmatched)
--   report = { unmatched = {bone names}, helpers = count, matched = count }
-- Side bones (names with L/R/Left/Right) are matched by what the camera shows:
-- a rig bone on the screen-left of the mirror axis takes the source limb that is
-- on the screen-left in the projected rest pose (so at Yaw 0 a rig "_L" bone on
-- the left of the picture follows Mixamo's Right limb, at Yaw 180 its Left limb).
-- When that is ambiguous (profiles) the bone's own L/R name decides.
function R.autoMap(rig, clip, cam)
  cam = cam or R.defaultCamera()
  local jointBySq = {}
  for _, j in ipairs(clip.joints) do jointBySq[squash(j.name)] = j.name end
  local restP = R.projectFrame({ yaw = cam.yaw, pitch = cam.pitch, roll = cam.roll, flip = cam.flip, scale = 1, keepHeight = cam.keepHeight }, clip, nil)

  local axis = rig.mirror and rig.mirror.axisX or 0
  if not axis or axis == 0 then
    local sum, n = 0, 0
    for _, b in ipairs(rig.bones) do
      if b.group ~= 0 then sum = sum + (b.ax + b.bx) / 2; n = n + 1 end
    end
    axis = (n > 0) and sum / n or 0
  end

  local function resolve(sp, prefix)
    for _, pr in ipairs(sp.pairs) do
      local h = jointBySq[squash(prefix .. pr[1])]
      local t = jointBySq[squash(prefix .. pr[2])]
      if h and t then return h, t end
    end
    return nil
  end

  local function screenX(joint)
    return restP[clip.byName[joint]][1]
  end

  local mapping, unmatched = {}, {}
  local helpers, matched = 0, 0
  for _, b in ipairs(rig.bones) do
    local m = { head = "", tail = "" }
    mapping[b.id] = m
    if b.group == 0 then
      helpers = helpers + 1
    else
      local base, side = parseSide(b.name)
      local sp = SPEC[squash(base)] or SPEC[squash(b.name)]
      if sp then
        local h, t
        if not sp.sided then
          h, t = resolve(sp, "")
        else
          local lh, lt = resolve(sp, "Left")
          local rh, rt = resolve(sp, "Right")
          local useLeft
          local mid = (b.ax + b.bx) / 2 - axis
          if lh and rh and math.abs(mid) >= 0.5 and math.abs(screenX(lh) - screenX(rh)) > 1e-3 then
            local leftIsScreenRight = screenX(lh) > screenX(rh)
            useLeft = (mid > 0) == leftIsScreenRight
          else
            useLeft = (side ~= "R")
          end
          if useLeft then h, t = lh, lt else h, t = rh, rt end
          if not h then h, t = lh, lt end
          if not h then h, t = rh, rt end
        end
        if h then m.head, m.tail = h, t; matched = matched + 1 end
      end
      if m.head == "" then unmatched[#unmatched + 1] = b.name end
    end
  end
  return mapping, { unmatched = unmatched, helpers = helpers, matched = matched }
end

-- Retarget ---------------------------------------------------------------------

-- Keeps only the keys needed to stay within `tols` (per channel) of the full
-- sampling when interpolated linearly. vals[i] = { rot, dx, dy }.
local function simplify(vals, tols)
  local n = #vals
  local keep = { [1] = true, [n] = true }
  local stack = { { 1, n } }
  while #stack > 0 do
    local seg = table.remove(stack)
    local a, b = seg[1], seg[2]
    local worst, wi = 0, nil
    for i = a + 1, b - 1 do
      local t = (i - a) / (b - a)
      local e = 0
      for c = 1, 3 do
        local lerp = vals[a][c] + (vals[b][c] - vals[a][c]) * t
        local err = math.abs(vals[i][c] - lerp) / tols[c]
        if err > e then e = err end
      end
      if e > worst then worst, wi = e, i end
    end
    if wi and worst > 1 then
      keep[wi] = true
      stack[#stack + 1] = { a, wi }
      stack[#stack + 1] = { wi, b }
    end
  end
  return keep
end

-- params:
--   cam        camera (R.defaultCamera() fields)
--   mapping    mapping[boneId] = { head = jointName, tail = jointName } (see autoMap)
--   mode       "absolute" (default) | "relative"
--              absolute: the rig bone takes the projected 3D direction as is;
--              relative: only the change from the 3D rest (bind) pose of the same
--              projection is applied on top of the rig's own rest angle.
--   name       animation name (default: clip name)
--   firstFrame, lastFrame   clip frame range (default: all)
--   keepEvery  true = key every frame; false (default) drops keys that linear
--              interpolation reproduces within tolAngle degrees / tolMove pixels
--   tolAngle (0.5), tolMove (0.1)
--   rootBone   rig bone id that receives the pelvis motion (default: the root of
--              the bone that follows the pelvis)
-- Returns anim, report or nil, message.
--   anim   = { name, frames, fps, interp = "linear", keys }  (no id: not in the rig yet)
--   report = { mapped, unmapped = {names}, rootBone, frames, keysBefore, keysAfter,
--              depth = { [frame] = { [boneId] = z } } }
function R.retarget(rig, clip, params)
  params = params or {}
  local cam = params.cam or R.defaultCamera()
  local map = params.mapping or {}
  local relative = params.mode == "relative"
  local f0 = math.max(1, math.min(clip.frames, math.floor(params.firstFrame or 1)))
  local f1 = math.max(f0, math.min(clip.frames, math.floor(params.lastFrame or clip.frames)))
  local n = f1 - f0 + 1
  if #rig.bones == 0 then return nil, "The rig has no bones." end

  -- resolve the mapping to joint indices
  local jh, jt, mappedCount = {}, {}, 0
  for _, b in ipairs(rig.bones) do
    local m = map[b.id]
    if m and m.head and m.tail and m.head ~= "" and m.tail ~= "" then
      local h, t = clip.byName[m.head], clip.byName[m.tail]
      if h and t and h ~= t then
        jh[b.id], jt[b.id] = h, t
        mappedCount = mappedCount + 1
      end
    end
  end
  if mappedCount == 0 then return nil, "No bone is mapped to a joint of the clip." end

  -- parents first
  local ordered, seen = {}, {}
  local function visit(b, depth)
    if seen[b.id] or depth > 512 then return end
    seen[b.id] = true
    local p = (b.parent ~= 0) and rig:get(b.parent) or nil
    if p then visit(p, depth + 1) end
    ordered[#ordered + 1] = b
  end
  for _, b in ipairs(rig.bones) do visit(b, 0) end

  -- pelvis joint and the rig root that follows it
  local pelvis
  for i, j in ipairs(clip.joints) do
    local sq = squash(j.name)
    if sq == "hips" or sq == "pelvis" then pelvis = i break end
  end
  local pick
  if params.rootBone and rig:get(params.rootBone) then
    pick = rig:get(params.rootBone)
  else
    for _, b in ipairs(ordered) do
      if jh[b.id] then
        if not pick then pick = b end
        if pelvis and jh[b.id] == pelvis then pick = b break end
      end
    end
  end
  local rootBone = pick and rig:rootOf(pick) or nil
  if not pelvis and pick and jh[pick.id] then pelvis = jh[pick.id] end

  -- source directions in the rest pose (for the relative mode)
  local restP = R.projectFrame(cam, clip, nil)
  local function dirAngle(P, h, t)
    local vx, vy = P[t][1] - P[h][1], P[t][2] - P[h][2]
    local k = cam.scale or 1
    if math.sqrt(vx * vx + vy * vy) < EPS * math.max(k, 1e-9) then return nil end
    return deg(atan(vy, vx))
  end

  local restAng = {}
  for _, b in ipairs(rig.bones) do restAng[b.id] = deg(atan(b.by - b.ay, b.bx - b.ax)) end

  local raw = {}                      -- raw[boneId][i] = { rot, dx, dy }
  local lastTarget, lastRot = {}, {}
  local depth = {}
  local p0 = pelvis and R.projectFrame(cam, clip, f0)[pelvis] or nil

  for i = 1, n do
    local P = R.projectFrame(cam, clip, f0 + i - 1)
    local Theta = {}
    depth[i] = {}
    for _, b in ipairs(ordered) do
      local thetaParent = (b.parent ~= 0) and Theta[b.parent] or 0
      local asm = rig:assemblyChannels(b.id)
      local rot = 0
      local isRoot = rootBone and b.id == rootBone.id

      if jh[b.id] then
        local h, t = jh[b.id], jt[b.id]
        local a = dirAngle(P, h, t)
        local target
        if a then
          if relative then
            local a0 = dirAngle(restP, h, t)
            target = a0 and (restAng[b.id] + wrap180(a - a0)) or a
          else
            target = a
          end
        end
        target = target or lastTarget[b.id] or (relative and restAng[b.id]) or dirAngle(restP, h, t) or restAng[b.id]
        lastTarget[b.id] = target
        local r = wrap180(wrap180(target - restAng[b.id] - thetaParent) - asm)
        if lastRot[b.id] ~= nil then r = lastRot[b.id] + wrap180(r - lastRot[b.id]) end
        lastRot[b.id] = r
        rot = r
        depth[i][b.id] = (P[h][3] + P[t][3]) / 2
      end
      Theta[b.id] = thetaParent + rot + asm

      if jh[b.id] or isRoot then
        local dx, dy = 0, 0
        if isRoot and pelvis and p0 then
          local pp = P[pelvis]
          dx, dy = pp[1] - p0[1], pp[2] - p0[2]
        end
        local list = raw[b.id]
        if not list then list = {}; raw[b.id] = list end
        list[i] = { rot, dx, dy }
      end
    end
  end

  -- keys (optionally thinned out)
  local keys, before, after = {}, 0, 0
  local tols = { params.tolAngle or 0.5, params.tolMove or 0.1, params.tolMove or 0.1 }
  for _, b in ipairs(rig.bones) do
    local list = raw[b.id]
    if list then
      local keep
      if params.keepEvery or n <= 2 then
        keep = {}
        for i = 1, n do keep[i] = true end
      else
        keep = simplify(list, tols)
      end
      local bk = {}
      for i = 1, n do
        before = before + 1
        if keep[i] then
          bk[fk(i)] = { rot = list[i][1], dx = list[i][2], dy = list[i][3] }
          after = after + 1
        end
      end
      keys[fk(b.id)] = bk
    end
  end

  local unmapped = {}
  for _, b in ipairs(rig.bones) do
    if b.group ~= 0 and not jh[b.id] then unmapped[#unmapped + 1] = b.name end
  end

  local anim = {
    name = params.name or clip.name, frames = n, fps = clip.fps, interp = "linear", keys = keys,
  }
  return anim, {
    mapped = mappedCount, unmapped = unmapped, rootBone = rootBone and rootBone.id or nil,
    frames = n, keysBefore = before, keysAfter = after, depth = depth,
  }
end

return R
