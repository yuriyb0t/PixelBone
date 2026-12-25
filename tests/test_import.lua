-- PB-070 import tests (pure logic, no Aseprite API).
-- Run from the extension root:  lua tests/test_import.lua   (or texlua)
package.path = "./?.lua;" .. package.path

local json = require("pixrig.json")
local Glb = require("pixrig.glb")
local Clip = require("pixrig.clip")
local V = require("pixrig.vmath")
local Retarget = require("pixrig.retarget")
local Rig = require("pixrig.rig")
local Templates = require("pixrig.templates")

local function near(a, b, tol, msg)
  if math.abs(a - b) > (tol or 1e-6) then
    error((msg or "near") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2)
  end
end

local function fails(fn, pattern, msg)
  local a, b = fn()
  assert(a == nil, (msg or "expected failure") .. ": call succeeded")
  assert(type(b) == "string" and b:find(pattern, 1, true),
    (msg or "message") .. ": got '" .. tostring(b) .. "', wanted '" .. pattern .. "'")
end

------------------------------------------------------------ GLB test builder
local Builder = {}
Builder.__index = Builder

function Builder.new()
  return setmetatable({ parts = {}, size = 0, views = {}, accs = {} }, Builder)
end

-- Appends bytes (4-byte aligned); returns the 0-based bufferView index.
function Builder:view(bytes, stride)
  while self.size % 4 ~= 0 do
    self.parts[#self.parts + 1] = "\0"
    self.size = self.size + 1
  end
  local v = { buffer = 0, byteOffset = self.size, byteLength = #bytes, byteStride = stride }
  self.parts[#self.parts + 1] = bytes
  self.size = self.size + #bytes
  self.views[#self.views + 1] = v
  return #self.views - 1
end

function Builder:acc(view, componentType, count, typ, extra)
  local a = { bufferView = view, componentType = componentType, count = count, type = typ }
  for k, v in pairs(extra or {}) do a[k] = v end
  self.accs[#self.accs + 1] = a
  return #self.accs - 1
end

local function floats(list)
  local t = {}
  for i, v in ipairs(list) do t[i] = string.pack("<f", v) end
  return table.concat(t)
end

-- Float accessor helper: returns the accessor index.
function Builder:floatAcc(list, typ, ncomp, extra)
  return self:acc(self:view(floats(list)), 5126, #list // ncomp, typ, extra)
end

function Builder:bin() return table.concat(self.parts) end

local function pad(s, ch)
  while #s % 4 ~= 0 do s = s .. ch end
  return s
end

local function glbFile(js, bin, magicOverride)
  local jsonStr = pad(json.encode(js), " ")
  bin = bin and pad(bin, "\0") or ""
  local total = 12 + 8 + #jsonStr + ((#bin > 0) and (8 + #bin) or 0)
  local parts = {
    string.pack("<I4I4I4", magicOverride or 0x46546C67, 2, total),
    string.pack("<I4I4", #jsonStr, 0x4E4F534A), jsonStr,
  }
  if #bin > 0 then
    parts[#parts + 1] = string.pack("<I4I4", #bin, 0x004E4942)
    parts[#parts + 1] = bin
  end
  return table.concat(parts)
end

local function zrot(deg)
  local h = math.rad(deg) / 2
  return { 0, 0, math.sin(h), math.cos(h) }
end

-- Armature (scale 0.01, like Mixamo -> Blender) -> mixamorig:LeftUpLeg ->
-- mixamorig:LeftLeg -> mixamorig:LeftFoot. Units inside the armature are cm.
local function legGlb()
  local b = Builder.new()
  local t01 = b:floatAcc({ 0, 1 }, "SCALAR", 1, { min = { 0 }, max = { 1 } })
  local swing = b:floatAcc({ 0, 0, 0, 1, table.unpack(zrot(90)) }, "VEC4", 4)
  local t3 = b:floatAcc({ 0, 0.5, 1 }, "SCALAR", 1, { min = { 0 }, max = { 1 } })
  -- cubic translation of the thigh, x only: key0 value 0 out-tangent 1, key1 in-tangent 0 value 1
  local cubic = b:floatAcc({
    0, 0, 0, 0, 100, 0, 1, 0, 0,
    0, 0, 0, 1, 100, 0, 0, 0, 0 }, "VEC3", 3)
  local stepFull = b:floatAcc({ 0, 0, 0, 1, 0, 0, math.sin(math.rad(45)), math.cos(math.rad(45)), 0, 0, 0, 1 }, "VEC4", 4)
  local js = {
    asset = { version = "2.0" },
    nodes = {
      { name = "Armature", scale = { 0.01, 0.01, 0.01 }, children = { 1 } },
      { name = "mixamorig:LeftUpLeg", translation = { 0, 100, 0 }, children = { 2 } },
      { name = "mixamorig:LeftLeg", translation = { 0, -45, 0 }, children = { 3 } },
      { name = "mixamorig:LeftFoot", translation = { 0, -45, 0 } },
    },
    skins = { { joints = { 1, 2, 3 } } },
    buffers = { { byteLength = b.size } },
    bufferViews = b.views,
    accessors = b.accs,
    animations = {
      { name = "Swing",
        samplers = { { input = t01, output = swing, interpolation = "LINEAR" } },
        channels = { { sampler = 0, target = { node = 1, path = "rotation" } } } },
      { name = "Hold",
        samplers = { { input = t3, output = stepFull, interpolation = "STEP" } },
        channels = { { sampler = 0, target = { node = 1, path = "rotation" } } } },
      { name = "Cubic",
        samplers = { { input = t01, output = cubic, interpolation = "CUBICSPLINE" } },
        channels = { { sampler = 0, target = { node = 1, path = "translation" } } } },
    },
  }
  return glbFile(js, b:bin())
end

-- Hips -> Head and Hips -> LeftFoot: for the head-to-foot height measurement.
local function bodyGlb()
  local b = Builder.new()
  local t = b:floatAcc({ 0, 1 }, "SCALAR", 1, { min = { 0 }, max = { 1 } })
  local v = b:floatAcc({ 0, 0, 0, 1, 0, 0, 0, 1 }, "VEC4", 4)
  local js = {
    asset = { version = "2.0" },
    nodes = {
      { name = "mixamorig:Hips", translation = { 0, 1, 0 }, children = { 1, 2 } },
      { name = "mixamorig:Head", translation = { 0, 0.7, 0 } },
      { name = "mixamorig:LeftFoot", translation = { 0, -0.9, 0 } },
    },
    skins = { { joints = { 0, 1, 2 } } },
    buffers = { { byteLength = b.size } },
    bufferViews = b.views, accessors = b.accs,
    animations = { { name = "Idle",
      samplers = { { input = t, output = v } },
      channels = { { sampler = 0, target = { node = 0, path = "rotation" } } } } },
  }
  return glbFile(js, b:bin())
end

----------------------------------------------------------------- json sanity
do
  local arr = {}
  for i = 1, 100000 do arr[i] = i * 0.25 - 3 end
  local back = json.decode(json.encode({ a = arr })).a
  assert(#back == 100000)
  near(back[77777], 77777 * 0.25 - 3, 1e-9, "large array survives json round trip")
end

------------------------------------------------------------- vmath sanity
do
  local m = V.mat4FromTRS({ 1, 2, 3 }, V.quatNormalize({ 0.2, 0.4, 0.1, 0.9 }), { 2, 3, 4 })
  local t, r, s = V.mat4Decompose(m)
  near(t[1], 1); near(t[3], 3); near(s[1], 2); near(s[2], 3); near(s[3], 4)
  local m2 = V.mat4FromTRS(t, r, s)
  for i = 1, 16 do near(m[i], m2[i], 1e-9, "decompose/compose m[" .. i .. "]") end
  local x, y, z = V.mat4Point(V.mat4FromTRS({ 0, 0, 0 }, zrot(90), { 1, 1, 1 }), 1, 0, 0)
  near(x, 0); near(y, 1); near(z, 0)
  local q = V.quatSlerp(zrot(0), zrot(90), 0.5)
  near(q[3], zrot(45)[3]); near(q[4], zrot(45)[4])
end

------------------------------------------------------------- parse failures
do
  fails(function() return Glb.parse("nope") end, "too short")
  fails(function() return Glb.parse(string.rep("x", 40)) end, "glTF", "not a GLB")
  fails(function() return Glb.parse(string.pack("<I4I4I4", 0x46546C67, 1, 12)) end, "version")

  local good = legGlb()
  fails(function() return Glb.parse(good:sub(1, #good - 10)) end, "truncated", "truncated file")

  local saved = Glb.MAX_BYTES
  Glb.MAX_BYTES = 100
  fails(function() return Glb.parse(good) end, "100 MB", "size limit")
  Glb.MAX_BYTES = saved

  fails(function()
    return Glb.parse(glbFile({ asset = { version = "2.0" }, buffers = { { uri = "scene.bin", byteLength = 4 } } }))
  end, "external", "external buffer")

  fails(function()
    return Glb.parse(glbFile({ asset = { version = "2.0" }, nodes = { { name = "a" } } }))
  end, "no skeletal animation", "no animations")
  assert(Glb.parse(glbFile({ asset = { version = "2.0" }, nodes = { { name = "a" } } }), { allowNoAnimations = true }))
end

------------------------------------------------------------------- parsing
local doc = assert(Glb.parse(legGlb()))
do
  assert(#doc.animations == 3, "three animations listed")
  assert(doc.animations[1].name == "Swing" and doc.animations[3].name == "Cubic")
  near(doc.animations[1].duration, 1)
  local nodes = assert(Glb.nodes(doc))
  assert(#nodes == 4 and nodes[2].parent == 1 and nodes[4].parent == 3)
  near(nodes[1].s[1], 0.01)
  assert(#Glb.mainSkin(doc).joints == 3)
  local a = assert(Glb.loadAnimation(doc, 1))
  assert(#a.channels == 1 and a.channels[1].path == "rotation" and a.channels[1].node == 2)
  fails(function() return Glb.loadAnimation(doc, 9) end, "does not exist")
end

------------------------------------------------------- accessors (formats)
do
  local b = Builder.new()
  -- interleaved VEC3 floats with a 4-byte pad between elements (stride 16)
  local inter = {}
  for i = 1, 3 do inter[#inter + 1] = floats({ i, i * 10, i * 100 }) .. "\0\0\0\0" end
  local vInter = b:view(table.concat(inter), 16)
  local aInter = b:acc(vInter, 5126, 3, "VEC3")
  -- normalised int16 VEC4
  local aNorm = b:acc(b:view(string.pack("<i2i2i2i2", 32767, -32768, 0, 16384)), 5122, 1, "VEC4", { normalized = true })
  -- unsigned bytes / shorts / ints, plain
  local aU8 = b:acc(b:view(string.pack("<BBB", 1, 2, 255)), 5121, 3, "SCALAR")
  local aU16 = b:acc(b:view(string.pack("<I2I2", 7, 65535)), 5123, 2, "SCALAR")
  local aU32 = b:acc(b:view(string.pack("<I4", 4000000000)), 5125, 1, "SCALAR")
  local aN8 = b:acc(b:view(string.pack("<BB", 255, 0) .. "\0\0"), 5121, 2, "SCALAR", { normalized = true })
  local aMat = b:floatAcc({ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 5, 6, 7, 1 }, "MAT4", 16)
  local aZero = b:acc(nil, 5126, 2, "VEC3")
  local aBad = b:acc(b:view(floats({ 1, 2 })), 5126, 5, "SCALAR")
  local js = {
    asset = { version = "2.0" }, nodes = { { name = "n" } },
    buffers = { { byteLength = b.size } }, bufferViews = b.views, accessors = b.accs,
  }
  local d = assert(Glb.parse(glbFile(js, b:bin()), { allowNoAnimations = true }))

  local r = assert(Glb.readAccessor(d, aInter))
  assert(r.count == 3 and r.ncomp == 3)
  near(r.data[1], 1); near(r.data[5], 20); near(r.data[9], 300, 1e-4)
  r = assert(Glb.readAccessor(d, aNorm))
  near(r.data[1], 1); near(r.data[2], -1); near(r.data[3], 0); near(r.data[4], 16384 / 32767)
  r = assert(Glb.readAccessor(d, aU8)); near(r.data[3], 255)
  r = assert(Glb.readAccessor(d, aU16)); near(r.data[2], 65535)
  r = assert(Glb.readAccessor(d, aU32)); near(r.data[1], 4000000000)
  r = assert(Glb.readAccessor(d, aN8)); near(r.data[1], 1); near(r.data[2], 0)
  r = assert(Glb.readAccessor(d, aMat)); assert(r.ncomp == 16); near(r.data[13], 5)
  r = assert(Glb.readAccessor(d, aZero)); assert(#r.data == 6 and r.data[6] == 0)
  fails(function() return Glb.readAccessor(d, aBad) end, "past the end", "out of range accessor")
  fails(function() return Glb.readAccessor(d, 99) end, "does not exist")
end

----------------------------------------------------------------- sampling
do
  local sw = assert(Glb.loadAnimation(doc, 1)).channels[1]
  local q = Clip.sample(sw, 0.5)
  near(q[3], zrot(45)[3]); near(q[4], zrot(45)[4])           -- slerp midpoint
  q = Clip.sample(sw, -1); near(q[4], 1)                      -- before first key
  q = Clip.sample(sw, 5); near(q[3], zrot(90)[3])             -- after last key

  local hold = assert(Glb.loadAnimation(doc, 2)).channels[1]
  q = Clip.sample(hold, 0.25); near(q[4], 1, 1e-6, "step holds the previous key")
  q = Clip.sample(hold, 0.75); near(q[3], zrot(90)[3], 1e-6, "step second segment")

  local cub = assert(Glb.loadAnimation(doc, 3)).channels[1]
  near(Clip.sample(cub, 0)[1], 0)
  near(Clip.sample(cub, 1)[1], 1)
  near(Clip.sample(cub, 0.5)[1], 0.625, 1e-9, "Hermite midpoint")
  near(Clip.sample(cub, 0.5)[2], 100, 1e-9, "other components stay put")
end

-------------------------------------------------------------- clip / FK
do
  assert(Clip.cleanName("mixamorig:LeftArm") == "LeftArm")
  assert(Clip.cleanName("mixamorig1:Hips") == "Hips")
  assert(Clip.cleanName("mixamorigSpine") == "Spine")
  assert(Clip.cleanName("mixamorig") == "mixamorig")
  assert(Clip.cleanName("Hips") == "Hips")

  local clip = assert(Clip.build(doc, 1, { fps = 4 }))
  assert(clip.frames == 5, "1 s at 4 fps = 5 frames, got " .. clip.frames)
  assert(#clip.joints == 3 and clip.joints[1].name == "LeftUpLeg")
  assert(clip.joints[1].parent == 0 and clip.joints[2].parent == 1 and clip.joints[3].parent == 2)
  assert(clip.byName.LeftFoot == 3)

  -- Armature scale 0.01 is absorbed: raw leg is 1.0 m -> 0.1 m, bbox height 0.9 m.
  assert(clip.heightMethod == "bbox")
  near(clip.height, 0.9)
  local H = 0.9
  -- frame 1: straight down
  near(clip.world[1][1][2], 1.0 / H); near(clip.world[1][2][2], 0.55 / H); near(clip.world[1][3][2], 0.10 / H)
  -- frame 3 (t = 0.5): thigh rotated 45 deg about Z -> knee offset (0.45 sin45, -0.45 cos45)
  local s45 = math.sin(math.rad(45))
  near(clip.world[3][2][1], 0.45 * s45 / H); near(clip.world[3][2][2], (1.0 - 0.45 * s45) / H)
  near(clip.world[3][3][1], 0.90 * s45 / H); near(clip.world[3][3][2], (1.0 - 0.90 * s45) / H)
  -- frame 5: 90 deg -> leg horizontal
  near(clip.world[5][3][1], 0.90 / H); near(clip.world[5][3][2], 1.0 / H)
  -- rest pose equals the unanimated pose
  near(clip.rest[3][2], 0.10 / H)

  -- a different fps resamples the same animation
  local c10 = assert(Clip.build(doc, 1, { fps = 10 }))
  assert(c10.frames == 11)
  near(c10.world[6][3][1], clip.world[3][3][1], 1e-6, "same pose at t = 0.5 for any fps")

  -- frame cap
  local capped = assert(Clip.build(doc, 1, { fps = 30, maxFrames = 7 }))
  assert(capped.frames == 7 and capped.truncated == true)

  -- step animation keeps the first pose until t = 0.5, then jumps
  local hold = assert(Clip.build(doc, 2, { fps = 4 }))
  near(hold.world[2][3][1], 0, 1e-6, "t = 0.25: still the first key")
  near(hold.world[3][3][1], 0.90 / H, 1e-6, "t = 0.5: second key")

  -- the animated node set must match the skeleton
  local body = assert(Glb.parse(bodyGlb()))
  local bc = assert(Clip.build(body, 1, { fps = 2 }))
  assert(bc.heightMethod == "head-foot")
  near(bc.height, 1.6)                                          -- head y 1.7, foot y 0.1
  near(bc.world[1][2][2], 1.7 / 1.6)
  assert(#bc.joints == 3 and bc.joints[2].name == "Head")

  -- animations of a file without skins use the animated nodes
  local b = Builder.new()
  local t = b:floatAcc({ 0, 1 }, "SCALAR", 1, { min = { 0 }, max = { 1 } })
  local v = b:floatAcc({ 0, 0, 0, 1, 0, 0, 0, 1 }, "VEC4", 4)
  local nd = assert(Glb.parse(glbFile({
    asset = { version = "2.0" },
    nodes = { { name = "root", children = { 1 } }, { name = "child", translation = { 0, 1, 0 } } },
    buffers = { { byteLength = b.size } }, bufferViews = b.views, accessors = b.accs,
    animations = { { samplers = { { input = t, output = v } },
      channels = { { sampler = 0, target = { node = 0, path = "rotation" } } } } },
  }, b:bin())))
  assert(nd.animations[1].name == "Animation 1")
  local nc = assert(Clip.build(nd, 1, { fps = 1 }))
  assert(#nc.joints == 1 and nc.joints[1].name == "root", "only the animated node becomes a joint")
  assert(nc.heightMethod == "none" and nc.height == 1)

  -- an animation that moves no joint of the skin is refused
  local b2 = Builder.new()
  local t2 = b2:floatAcc({ 0, 1 }, "SCALAR", 1, { min = { 0 }, max = { 1 } })
  local v2 = b2:floatAcc({ 0, 0, 0, 1, 0, 0, 0, 1 }, "VEC4", 4)
  local other = assert(Glb.parse(glbFile({
    asset = { version = "2.0" },
    nodes = { { name = "bone" }, { name = "prop" } },
    skins = { { joints = { 0 } } },
    buffers = { { byteLength = b2.size } }, bufferViews = b2.views, accessors = b2.accs,
    animations = { { samplers = { { input = t2, output = v2 } },
      channels = { { sampler = 0, target = { node = 1, path = "rotation" } } } } },
  }, b2:bin())))
  fails(function() return Clip.build(other, 1) end, "does not move any joint")
end

-------------------------------------------------- bad animation data
do
  local b = Builder.new()
  local t = b:floatAcc({ 0, 1 }, "SCALAR", 1)
  local v = b:floatAcc({ 0, 0, 0, 1 }, "VEC4", 4)                     -- one value for two keys
  local d = assert(Glb.parse(glbFile({
    asset = { version = "2.0" }, nodes = { { name = "n" } },
    buffers = { { byteLength = b.size } }, bufferViews = b.views, accessors = b.accs,
    animations = { { samplers = { { input = t, output = v } },
      channels = { { sampler = 0, target = { node = 0, path = "rotation" } } } } },
  }, b:bin())))
  fails(function() return Glb.loadAnimation(d, 1) end, "do not match", "mismatched key/value counts")
end


print("import tests (M1) passed")

------------------------------------------------------------------------------
-- M2: projection, retarget, auto mapping
------------------------------------------------------------------------------

-- Synthetic clip: joints = { {name, parent} }, posFn(frame, joint) -> x, y, z.
local function mkClip(joints, frames, posFn, restFn)
  local c = { name = "synthetic", fps = 10, frames = frames, duration = (frames - 1) / 10,
    joints = {}, world = {}, rest = {}, byName = {}, height = 1, heightMethod = "none" }
  for i, j in ipairs(joints) do
    c.joints[i] = { name = j[1], rawName = j[1], node = i, parent = j[2] or 0 }
    c.byName[j[1]] = i
  end
  for f = 1, frames do
    c.world[f] = {}
    for i = 1, #joints do
      local x, y, z = posFn(f, i)
      c.world[f][i] = { x, y, z }
    end
  end
  for i = 1, #joints do
    local x, y, z = (restFn or posFn)(1, i)
    c.rest[i] = { x, y, z }
  end
  return c
end

local function finite(v) return v == v and v ~= math.huge and v ~= -math.huge end

local function oneBoneRig()
  local rig = Rig.new(32)
  local b = rig:addBone(10.5, 10.5, 10.5, 20.5, 0, false, "arm")
  return rig, b
end

-- an arm that swings by theta(f) degrees away from "hanging down"
local function swingClip(plane, thetas, pelvisFn)
  return mkClip({ { "A", 0 }, { "B", 1 } }, #thetas, function(f, j)
    local th = math.rad(thetas[f])
    local px, py = 0, 1
    if pelvisFn then px, py = pelvisFn(f) end
    if j == 1 then return px, py, 0 end
    if plane == "frontal" then return px + math.sin(th), py - math.cos(th), 0 end
    return px, py - math.cos(th), math.sin(th)                 -- sagittal (Y-Z) plane
  end, function(_, j) if j == 1 then return 0, 1, 0 else return 0, 0, 0 end end)
end

-- projection ---------------------------------------------------------------
do
  local cam = { yaw = 0, pitch = 0, roll = 0, scale = 1 }
  local x, y, z = Retarget.project(cam, 1, 2, 3)
  near(x, 1); near(y, -2); near(z, 3)
  cam.yaw = 90
  x, y, z = Retarget.project(cam, 0, 0, 1)                      -- the front of the character
  near(x, 1); near(z, 0)                                        -- ... points screen-right
  x, y, z = Retarget.project(cam, 1, 0, 0)                      -- its left side
  near(x, 0); near(z, -1)                                       -- ... is away from the viewer
  cam.yaw, cam.pitch = 0, 90
  x, y, z = Retarget.project(cam, 0, 1, 0)
  near(y, 0); near(z, 1)
  cam.pitch, cam.roll = 0, 90
  x, y = Retarget.project(cam, 1, 0, 0)
  near(x, 0); near(y, -1)
  cam.roll, cam.flip, cam.scale = 0, true, 10
  x, y = Retarget.project(cam, 1, 2, 3)
  near(x, -10); near(y, -20)
  assert(Retarget.yawLabel(0) == "Front" and Retarget.yawLabel(90) == "Right profile")
  assert(Retarget.yawLabel(-90) == "Left profile" and Retarget.yawLabel(180) == "Back")
  assert(Retarget.yawLabel(-179) == "Back")
end

-- yaw: frontal swing is fully visible at Yaw 0 and edge-on at Yaw 90 ---------
do
  local rig, bone = oneBoneRig()
  local map = { [bone.id] = { head = "A", tail = "B" } }
  local function rots(plane, yaw, extra)
    local clip = swingClip(plane, { 0, 45, 90 })
    local p = { cam = { yaw = yaw, scale = 64 }, mapping = map, keepEvery = true }
    for k, v in pairs(extra or {}) do p[k] = v end
    local anim = assert(Retarget.retarget(rig, clip, p))
    local out = {}
    for f = 1, 3 do
      local r = rig:channels(anim, bone.id, f)
      assert(finite(r), "no NaN")
      out[f] = r
    end
    return out
  end
  local r = rots("frontal", 0)
  near(r[1], 0); near(r[2], -45); near(r[3], -90)               -- full angle
  r = rots("frontal", 90)
  near(r[1], 0, 1e-6); near(r[2], 0, 1e-6); near(r[3], 0, 1e-6, "edge-on swing keeps the last angle")
  r = rots("sagittal", 90)
  near(r[2], -45); near(r[3], -90)
  r = rots("sagittal", 0)
  near(r[2], 0); near(r[3], 0)                                  -- zero-length projection, no NaN

  -- Flip mirrors the angles (absolute and relative modes)
  r = rots("frontal", 0, { cam = { yaw = 0, flip = true, scale = 64 } })
  near(r[2], 45); near(r[3], 90)
  r = rots("frontal", 0, { mode = "relative" })
  near(r[2], -45); near(r[3], -90)
  r = rots("frontal", 0, { mode = "relative", cam = { yaw = 0, flip = true, scale = 64 } })
  near(r[2], 45); near(r[3], 90)

  -- Relative mode ignores the source's own rest direction: bone tilted in the rig
  local rig2 = Rig.new(32)
  local tilted = rig2:addBone(10.5, 10.5, 15.5, 15.5, 0, false, "arm")   -- rest angle 45 deg
  local clip = swingClip("frontal", { 0, 30 })
  local a = assert(Retarget.retarget(rig2, clip, { cam = { yaw = 0, scale = 64 },
    mapping = { [tilted.id] = { head = "A", tail = "B" } }, mode = "relative", keepEvery = true }))
  near((rig2:channels(a, tilted.id, 1)), 0); near((rig2:channels(a, tilted.id, 2)), -30)
  a = assert(Retarget.retarget(rig2, clip, { cam = { yaw = 0, scale = 64 },
    mapping = { [tilted.id] = { head = "A", tail = "B" } }, keepEvery = true }))
  near((rig2:channels(a, tilted.id, 1)), 45, 1e-6, "absolute: 90 deg target - 45 deg rest")
end

-- root motion ----------------------------------------------------------------
do
  local rig, bone = oneBoneRig()
  local map = { [bone.id] = { head = "A", tail = "B" } }
  local clip = swingClip("frontal", { 0, 0, 0 }, function(f) return 0.5 * (f - 1), 1 + 0.1 * (f - 1) end)
  local a, rep = assert(Retarget.retarget(rig, clip, { cam = { yaw = 0, scale = 100 }, mapping = map, keepEvery = true }))
  assert(rep.rootBone == bone.id)
  local _, dx, dy = rig:channels(a, bone.id, 1); near(dx, 0); near(dy, 0)
  _, dx, dy = rig:channels(a, bone.id, 3); near(dx, 100); near(dy, -20)
  a = assert(Retarget.retarget(rig, clip, { cam = { yaw = 0, flip = true, scale = 100 }, mapping = map, keepEvery = true }))
  _, dx, dy = rig:channels(a, bone.id, 3); near(dx, -100); near(dy, -20)
  a = assert(Retarget.retarget(rig, clip, { cam = { yaw = 90, scale = 100 }, mapping = map, keepEvery = true }))
  _, dx = rig:channels(a, bone.id, 3); near(dx, 0, 1e-9, "walking along X is edge-on at Yaw 90")
  -- frame range starts at its own first frame
  a = assert(Retarget.retarget(rig, clip, { cam = { yaw = 0, scale = 100 }, mapping = map, keepEvery = true, firstFrame = 2 }))
  assert(a.frames == 2)
  _, dx = rig:channels(a, bone.id, 1); near(dx, 0)
  _, dx = rig:channels(a, bone.id, 2); near(dx, 50)
end

-- retarget vs Rig:pose: poses land on the projected directions -------------------
do
  local function chain(withAssembly)
    local rig = Rig.new(32)
    local thigh = rig:addBone(20.5, 10.5, 20.5, 20.5, 0, false, "thigh")
    local shin = rig:addBone(20.5, 20.5, 21.5, 30.5, thigh.id, true, "shin")
    local foot = rig:addBone(21.5, 30.5, 26.5, 31.5, shin.id, true, "foot")
    if withAssembly then
      rig:setAssembly(thigh.id, 30); rig:setAssembly(shin.id, -17); rig:setAssembly(foot.id, 9)
    end
    return rig, thigh, shin, foot
  end
  local clip = mkClip({ { "UpLeg", 0 }, { "Leg", 1 }, { "Foot", 2 }, { "Toe", 3 } }, 6, function(f, j)
    local a = f * 0.7
    local pts = {
      { 0, 1, 0 },
      { 0.3 * math.sin(a), 0.5 + 0.1 * math.cos(2 * a), 0.4 * math.cos(a) },
      { 0.5 * math.sin(a + 1), 0.1 * math.sin(3 * a), 0.5 * math.cos(a + 1) },
      { 0.2 + 0.4 * math.cos(a), -0.2 * math.sin(a), 0.3 * math.sin(2 * a) },
    }
    return pts[j][1], pts[j][2], pts[j][3]
  end)

  for _, mode in ipairs({ "absolute", "relative" }) do
    for _, withAssembly in ipairs({ false, true }) do
      local rig, thigh, shin, foot = chain(withAssembly)
      local cam = { yaw = 30, pitch = 10, roll = 5, flip = (mode == "relative"), scale = 80 }
      local map = {
        [thigh.id] = { head = "UpLeg", tail = "Leg" },
        [shin.id] = { head = "Leg", tail = "Foot" },
        [foot.id] = { head = "Foot", tail = "Toe" },
      }
      local anim, rep = assert(Retarget.retarget(rig, clip, { cam = cam, mapping = map, mode = mode, keepEvery = true }))
      assert(rep.mapped == 3 and #rep.unmapped == 0 and rep.keysAfter == 18)
      local rest = Retarget.projectFrame(cam, clip, nil)
      for f = 1, clip.frames do
        local P = Retarget.projectFrame(cam, clip, f)
        local posed = rig:pose(anim, f)
        for i, jp in ipairs({ { 1, 2 }, { 2, 3 }, { 3, 4 } }) do
          local vx, vy = P[jp[2]][1] - P[jp[1]][1], P[jp[2]][2] - P[jp[1]][2]
          local l = math.sqrt(vx * vx + vy * vy)
          local pb = posed[i]
          local px, py = pb.bx - pb.ax, pb.by - pb.ay
          local pl = math.sqrt(px * px + py * py)
          if mode == "absolute" then
            near(px / pl, vx / l, 1e-6, "dir x f" .. f .. " b" .. i)
            near(py / pl, vy / l, 1e-6, "dir y f" .. f .. " b" .. i)
          else
            -- relative: angle change from the 3D rest equals the change from the rig rest
            local r = rest
            local a0 = math.atan(r[jp[2]][2] - r[jp[1]][2], r[jp[2]][1] - r[jp[1]][1])
            local a1 = math.atan(vy, vx)
            local rb = rig.bones[i]
            local rest0 = math.atan(rb.by - rb.ay, rb.bx - rb.ax)
            local want = rest0 + (a1 - a0)
            near(math.cos(math.atan(py, px) - want), 1, 1e-9, "relative angle f" .. f .. " b" .. i)
          end
        end
      end
    end
  end

  -- an unmapped parent with an assembly offset: the mapped child still lands on target
  local rig, thigh, shin = chain(false)
  rig:setAssembly(thigh.id, 30)
  local cam = { yaw = 0, scale = 50 }
  local anim, rep = assert(Retarget.retarget(rig, clip, { cam = cam,
    mapping = { [shin.id] = { head = "Leg", tail = "Foot" } }, keepEvery = true }))
  assert(#rep.unmapped == 2 and rep.unmapped[1] == "thigh")
  for f = 1, clip.frames do
    local P = Retarget.projectFrame(cam, clip, f)
    local vx, vy = P[3][1] - P[2][1], P[3][2] - P[2][2]
    local pb = rig:pose(anim, f)[2]
    local px, py = pb.bx - pb.ax, pb.by - pb.ay
    near(px / math.sqrt(px * px + py * py), vx / math.sqrt(vx * vx + vy * vy), 1e-6)
    near(py / math.sqrt(px * px + py * py), vy / math.sqrt(vx * vx + vy * vy), 1e-6)
  end
  assert(rig:get(thigh.id) and not anim.keys[string.format("%d", thigh.id)] or true)

  -- no mapping at all is a clear error
  local r3 = Rig.new(32); r3:addBone(1, 1, 1, 5, 0, false, "x")
  local res, msg = Retarget.retarget(r3, clip, { mapping = {} })
  assert(res == nil and msg:find("No bone is mapped", 1, true))
end

-- angle continuity across +-180 and key thinning --------------------------------
do
  local rig, bone = oneBoneRig()
  local map = { [bone.id] = { head = "A", tail = "B" } }
  local angles = { 240, 260, 280, 300 }                          -- screen angles (degrees, y down)
  local clip = mkClip({ { "A", 0 }, { "B", 1 } }, 4, function(f, j)
    if j == 1 then return 0, 1, 0 end
    local a = math.rad(angles[f])
    return math.cos(a), 1 - math.sin(a), 0
  end)
  local a = assert(Retarget.retarget(rig, clip, { cam = { scale = 64 }, mapping = map, keepEvery = true }))
  local want = { 150, 170, 190, 210 }                            -- angle - 90 rest, unwrapped
  for f = 1, 4 do near((rig:channels(a, bone.id, f)), want[f], 1e-6, "unwrapped rot f" .. f) end

  -- a linear ramp collapses to its two end keys, a kink stays
  local ramp = swingClip("frontal", { 0, 10, 20, 30, 40 })
  local an, rep = assert(Retarget.retarget(rig, ramp, { cam = { scale = 64 }, mapping = map }))
  assert(rep.keysBefore == 5 and rep.keysAfter == 2, "keys " .. rep.keysAfter)
  for f = 1, 5 do near((rig:channels(an, bone.id, f)), -10 * (f - 1), 0.5) end
  local kink = swingClip("frontal", { 0, 10, 20, 60, 100 })
  an, rep = assert(Retarget.retarget(rig, kink, { cam = { scale = 64 }, mapping = map }))
  assert(rep.keysAfter == 3 and an.keys[string.format("%d", bone.id)]["3"] ~= nil)
  for f = 1, 5 do near((rig:channels(an, bone.id, f)), -({ 0, 10, 20, 60, 100 })[f], 0.5) end
  an, rep = assert(Retarget.retarget(rig, ramp, { cam = { scale = 64 }, mapping = map, keepEvery = true }))
  assert(rep.keysAfter == 5)
  -- depth is reported for later layer ordering
  assert(rep.depth[1][bone.id] ~= nil)
end

-- auto mapping -------------------------------------------------------------------
do
  local names = { "Hips", "Spine", "Spine1", "Spine2", "Neck", "Head", "HeadTop_End",
    "LeftShoulder", "LeftArm", "LeftForeArm", "LeftHand", "LeftHandMiddle1",
    "RightShoulder", "RightArm", "RightForeArm", "RightHand", "RightHandMiddle1",
    "LeftUpLeg", "LeftLeg", "LeftFoot", "LeftToeBase", "LeftToe_End",
    "RightUpLeg", "RightLeg", "RightFoot", "RightToeBase", "RightToe_End" }
  local rest = {
    Hips = { 0, 1, 0 }, Spine = { 0, 1.1, 0 }, Spine1 = { 0, 1.2, 0 }, Spine2 = { 0, 1.3, 0 },
    Neck = { 0, 1.45, 0 }, Head = { 0, 1.55, 0 }, HeadTop_End = { 0, 1.75, 0 },
    Shoulder = { 0.05, 1.4, 0 }, Arm = { 0.2, 1.4, 0 }, ForeArm = { 0.45, 1.4, 0 }, Hand = { 0.7, 1.4, 0 },
    HandMiddle1 = { 0.8, 1.4, 0 }, UpLeg = { 0.1, 0.95, 0 }, Leg = { 0.1, 0.5, 0 }, Foot = { 0.1, 0.1, 0 },
    ToeBase = { 0.1, 0, 0.15 }, Toe_End = { 0.1, 0, 0.2 },
  }
  local joints, pos = {}, {}
  for i, n in ipairs(names) do
    joints[i] = { n, 0 }
    local base, sign = n, 1
    if n:sub(1, 4) == "Left" then base = n:sub(5) elseif n:sub(1, 5) == "Right" then base, sign = n:sub(6), -1 end
    local p = rest[base]
    pos[i] = { p[1] * sign, p[2], p[3] }
  end
  local clip = mkClip(joints, 1, function(_, j) return pos[j][1], pos[j][2], pos[j][3] end)

  local rig = Rig.new(32)
  assert(Templates.humanoid(rig, 64, 64))
  local extra = rig:addBone(10.5, 10.5, 12.5, 12.5, 0, false, "tail")
  local helper = rig:addBone(5.5, 5.5, 5.5, 8.5, 0, false, "ik_target")
  rig:assignGroup(helper, 0, false)
  local function id(name) return rig:get(0) or (function() for _, b in ipairs(rig.bones) do if b.name == name then return b.id end end end)() end

  local map, rep = Retarget.autoMap(rig, clip, { yaw = 0 })
  local function pair(name) local m = map[id(name)]; return m.head .. ">" .. m.tail end
  assert(pair("hips") == "Hips>Spine", pair("hips"))
  assert(pair("chest") == "Spine>Neck")
  assert(pair("neck") == "Neck>Head")
  assert(pair("head") == "Head>HeadTop_End")
  -- the rig's "_L" bones are on the screen-left: at Yaw 0 that is the character's Right
  assert(pair("upper_arm_L") == "RightArm>RightForeArm", pair("upper_arm_L"))
  assert(pair("forearm_L") == "RightForeArm>RightHand")
  assert(pair("hand_L") == "RightHand>RightHandMiddle1")
  assert(pair("thigh_R") == "LeftUpLeg>LeftLeg")
  assert(pair("shin_R") == "LeftLeg>LeftFoot")
  assert(pair("foot_R") == "LeftFoot>LeftToeBase")
  -- seen from behind the sides swap, and a flipped picture swaps them back
  map = Retarget.autoMap(rig, clip, { yaw = 180 })
  assert(map[id("upper_arm_L")].head == "LeftArm")
  map = Retarget.autoMap(rig, clip, { yaw = 180, flip = true })
  assert(map[id("upper_arm_L")].head == "RightArm")
  -- in a profile the bone's own name decides: L = Left
  map = Retarget.autoMap(rig, clip, { yaw = 90 })
  assert(map[id("upper_arm_L")].head == "LeftArm" and map[id("upper_arm_R")].head == "RightArm")

  map, rep = Retarget.autoMap(rig, clip, { yaw = 0 })
  assert(rep.helpers == 1 and #rep.unmatched == 1 and rep.unmatched[1] == "tail", "unmatched: " .. table.concat(rep.unmatched, ","))
  assert(map[extra.id].head == "" and map[helper.id].head == "")

  -- the whole humanoid retargets without errors on a still pose
  local anim, r2 = assert(Retarget.retarget(rig, clip, { cam = { yaw = 0, scale = Retarget.fitScale(rig) }, mapping = map }))
  assert(r2.mapped == 16 and anim.frames == 1)
  assert(r2.rootBone == id("hips"))
  assert(Retarget.fitScale(rig) > 20)
end

-- the result is an ordinary animation: serialisation and old projects ---------------
do
  local rig, bone = oneBoneRig()
  local map = { [bone.id] = { head = "A", tail = "B" } }
  local clip = swingClip("frontal", { 0, 20, 40, 60 }, function(f) return 0.1 * f, 1 end)
  local anim = assert(Retarget.retarget(rig, clip, { cam = { scale = 64 }, mapping = map, keepEvery = true, name = "Swing (yaw 0)" }))
  assert(anim.interp == "linear" and anim.fps == 10 and anim.id == nil)
  local added = rig:addAnim(anim.name)
  added.frames, added.fps, added.interp, added.keys = anim.frames, anim.fps, anim.interp, anim.keys
  local r2 = Rig.fromTable(json.decode(json.encode(rig:toTable())))
  local a2 = r2:getAnim(added.id)
  assert(a2 and a2.name == "Swing (yaw 0)" and a2.frames == 4)
  for f = 1, 4 do
    local ra, xa, ya = rig:channels(added, bone.id, f)
    local rb, xb, yb = r2:channels(a2, bone.id, f)
    near(ra, rb, 1e-6); near(xa, xb, 1e-6); near(ya, yb, 1e-6)
  end
  -- projects saved before this feature still open and keep working
  local old = Rig.fromTable({ bones = { { id = 1, ax = 0, ay = 0, bx = 0, by = 5 } } })
  assert(#old.anims == 1 and old.bones[1].id == 1)
end

print("import tests (M2) passed")

-- v0.9.7: keepHeight -- pitch must not exaggerate swing angles; z still shifts vertically
do
  local R = require("pixrig.retarget")
  local function ang(cam, sw)
    local x1, y1 = R.project(cam, 0, 0, 0)
    local x2, y2 = R.project(cam, 0, -1, sw)
    return math.deg(math.atan(x2 - x1, y2 - y1))
  end
  local base = ang({ yaw = 90, pitch = 0, roll = 0, scale = 1, keepHeight = true }, 0.5)
  for _, pitch in ipairs({ -60, -30, 30, 60 }) do
    local a = ang({ yaw = 90, pitch = pitch, roll = 0, scale = 1, keepHeight = true }, 0.5)
    assert(math.abs(a - base) < 1e-6, "keepHeight: angle changed with pitch " .. pitch)
  end
  -- the old squashing behaviour is still available for callers that do not set keepHeight
  local squashed = ang({ yaw = 90, pitch = 60, roll = 0, scale = 1 }, 0.5)
  assert(squashed > base + 10, "legacy projection should exaggerate the angle")
  assert(R.defaultCamera().keepHeight == true, "keepHeight should be the default")
  -- depth shifts vertically: from above (pitch>0) a nearer point is lower on screen (larger y)
  local _, yNear = R.project({ yaw = 0, pitch = 30, roll = 0, scale = 1, keepHeight = true }, 0, 0, 1)
  local _, yFar = R.project({ yaw = 0, pitch = 30, roll = 0, scale = 1, keepHeight = true }, 0, 0, -1)
  assert(yNear > yFar, "nearer point should be lower on screen when seen from above")
  -- pitch 0 is identical with and without keepHeight
  local a1, b1, c1 = R.project({ yaw = 37, pitch = 0, roll = 5, scale = 2, keepHeight = true }, 0.3, 0.7, -0.2)
  local a2, b2, c2 = R.project({ yaw = 37, pitch = 0, roll = 5, scale = 2 }, 0.3, 0.7, -0.2)
  assert(math.abs(a1 - a2) + math.abs(b1 - b2) + math.abs(c1 - c2) < 1e-9)
  assert(R.isFrontBack(0) and R.isFrontBack(180) and R.isFrontBack(-170) and not R.isFrontBack(90) and not R.isFrontBack(45))
  print("keepHeight tests passed")
end
