-- GLB (binary glTF 2.0) reader for the 3D animation import (PB-070).
-- Pure Lua: takes the file CONTENT as a string; reading the file itself
-- (io.open "rb") is the UI layer's job.
--
-- Not supported (rejected with a clear message): non-GLB input, buffers with a
-- uri (external .bin or data: URIs), files over 100 MB, files without skeletal
-- animation, sparse accessors, meshopt-compressed buffer views.
--
-- Index convention: glTF indices are 0-based, but everything this module
-- RETURNS uses 1-based Lua indices (node 1 = glTF node 0). doc.json is the raw
-- decoded JSON, so raw glTF indices must be shifted by one when used there.

local json = require("pixrig.json")
local V = require("pixrig.vmath")

local G = {}
G.MAX_BYTES = 100 * 1024 * 1024

local MAGIC, CHUNK_JSON, CHUNK_BIN = 0x46546C67, 0x4E4F534A, 0x004E4942

-- componentType -> { unpack format, byte size, normalisation divisor, signed }
local COMP = {
  [5120] = { "b", 1, 127, true },
  [5121] = { "B", 1, 255, false },
  [5122] = { "i2", 2, 32767, true },
  [5123] = { "I2", 2, 65535, false },
  [5125] = { "I4", 4, nil, false },
  [5126] = { "f", 4, nil, true },
}
local NCOMP = { SCALAR = 1, VEC2 = 2, VEC3 = 3, VEC4 = 4, MAT2 = 4, MAT3 = 9, MAT4 = 16 }
local PATH_COMPONENTS = { translation = 3, rotation = 4, scale = 3 }
local INTERP = { LINEAR = true, STEP = true, CUBICSPLINE = true }

-- Parsing ------------------------------------------------------------------

-- opts.allowNoAnimations: accept files without animation (default: reject).
-- Returns doc, or nil, message.
function G.parse(data, opts)
  opts = opts or {}
  if type(data) ~= "string" then return nil, "No file data." end
  if #data > G.MAX_BYTES then
    return nil, "The file is larger than 100 MB; refusing to load it."
  end
  if #data < 12 then return nil, "Not a GLB file (the file is too short)." end

  local magic, version, length = string.unpack("<I4I4I4", data)
  if magic ~= MAGIC then
    return nil, "Not a GLB file (no 'glTF' header). Export a binary .glb; .gltf files with a separate .bin are not supported."
  end
  if version ~= 2 then
    return nil, "Unsupported glTF container version " .. tostring(version) .. " (only version 2)."
  end
  if length > #data then return nil, "The GLB file is truncated." end

  local pos, jsonStr, binStart, binLength = 13, nil, nil, nil
  while pos + 7 <= length do
    local clen, ctype = string.unpack("<I4I4", data, pos)
    local s = pos + 8
    local e = s + clen - 1
    if e > length then return nil, "Corrupted GLB: a chunk runs past the end of the file." end
    if ctype == CHUNK_JSON and not jsonStr then
      jsonStr = data:sub(s, e)
    elseif ctype == CHUNK_BIN and not binStart then
      binStart, binLength = s, clen
    end
    pos = e + 1
  end
  if not jsonStr then return nil, "Corrupted GLB: no JSON chunk." end

  local ok, js = pcall(json.decode, jsonStr)
  if not ok or type(js) ~= "table" then
    return nil, "Corrupted GLB: the JSON chunk cannot be read."
  end
  local ver = js.asset and js.asset.version
  if type(ver) == "string" and ver:sub(1, 1) ~= "2" then
    return nil, "Unsupported glTF version " .. ver .. " (only 2.x)."
  end

  for i, b in ipairs(js.buffers or {}) do
    if b.uri ~= nil then
      return nil, "This file uses external or embedded-URI buffers (buffer " .. (i - 1)
        .. "). Export a single self-contained .glb."
    end
  end

  local doc = { json = js, data = data, binStart = binStart, binLength = binLength, cache = {} }
  doc.animations = G.animationInfo(doc)
  if #doc.animations == 0 and not opts.allowNoAnimations then
    return nil, "This file contains no skeletal animation (no translation/rotation/scale channels)."
  end
  return doc
end

-- Accessors ----------------------------------------------------------------

-- Returns { count, ncomp, data } where data is a flat 1-based array of
-- count * ncomp numbers (element i, component k at data[(i-1)*ncomp + k]),
-- or nil, message. Normalised integer types are converted to floats.
function G.readAccessor(doc, idx)
  if doc.cache[idx] then return doc.cache[idx] end
  local js = doc.json
  local acc = js.accessors and js.accessors[idx + 1]
  if not acc then return nil, "Accessor " .. tostring(idx) .. " does not exist." end
  local comp, nc = COMP[acc.componentType], NCOMP[acc.type]
  if not comp or not nc then
    return nil, "Accessor " .. idx .. " has an unsupported type."
  end
  if acc.sparse then return nil, "Sparse accessors are not supported." end

  local count = acc.count or 0
  local out = {}
  if acc.bufferView == nil then
    for i = 1, count * nc do out[i] = 0 end
  else
    local bv = js.bufferViews and js.bufferViews[acc.bufferView + 1]
    if not bv then return nil, "Accessor " .. idx .. ": buffer view not found." end
    if bv.extensions and bv.extensions.EXT_meshopt_compression then
      return nil, "Compressed (meshopt) animation data is not supported. Export without compression."
    end
    if (bv.buffer or 0) ~= 0 then
      return nil, "Accessor " .. idx .. " reads from a buffer other than the embedded one."
    end
    if not doc.binStart then return nil, "The GLB has no BIN chunk." end

    local csize = comp[2]
    local elem = csize * nc
    local stride = bv.byteStride or elem
    if stride < elem then return nil, "Accessor " .. idx .. ": invalid byteStride." end
    local base = (bv.byteOffset or 0) + (acc.byteOffset or 0)
    local last = base + ((count > 0) and ((count - 1) * stride + elem) or 0)
    if base < 0 or last > doc.binLength then
      return nil, "Accessor " .. idx .. " reads past the end of the BIN chunk."
    end

    local fmt = "<" .. comp[1]
    local div = (acc.normalized and comp[3]) or nil
    local signed = comp[4]
    local unpack, data = string.unpack, doc.data
    local p0 = doc.binStart + base
    local n = 0
    for i = 0, count - 1 do
      local p = p0 + i * stride
      for k = 0, nc - 1 do
        local v = unpack(fmt, data, p + k * csize)
        if div then
          v = v / div
          if signed and v < -1 then v = -1 end
        end
        n = n + 1
        out[n] = v
      end
    end
  end
  local res = { count = count, ncomp = nc, data = out }
  doc.cache[idx] = res
  return res
end

-- Nodes and skins ----------------------------------------------------------

-- Returns the node list (1-based) or nil, message. Each node:
-- { index, name, parent (index|nil), children = {indices}, t = {x,y,z},
--   r = {x,y,z,w}, s = {x,y,z}, skin (index|nil) }.
-- Matrix nodes are decomposed into t/r/s.
function G.nodes(doc)
  if doc.nodeList then return doc.nodeList end
  local raw = doc.json.nodes or {}
  local list = {}
  for i, n in ipairs(raw) do
    local node = {
      index = i, name = n.name or ("node" .. (i - 1)), children = {},
      skin = (n.skin ~= nil) and (n.skin + 1) or nil,
    }
    if type(n.matrix) == "table" and #n.matrix == 16 then
      node.t, node.r, node.s = V.mat4Decompose(n.matrix)
    else
      local t, r, s = n.translation, n.rotation, n.scale
      node.t = (t and #t >= 3) and { t[1], t[2], t[3] } or { 0, 0, 0 }
      node.r = (r and #r >= 4) and V.quatNormalize(r) or { 0, 0, 0, 1 }
      node.s = (s and #s >= 3) and { s[1], s[2], s[3] } or { 1, 1, 1 }
    end
    list[i] = node
  end
  for i, n in ipairs(raw) do
    for _, c in ipairs(n.children or {}) do
      local ch = list[c + 1]
      if not ch then return nil, "Node " .. (i - 1) .. " refers to a missing child." end
      if ch.parent then return nil, "Node " .. c .. " has more than one parent." end
      ch.parent = i
      list[i].children[#list[i].children + 1] = c + 1
    end
  end
  for i = 1, #list do
    local cur, guard = list[i], 0
    while cur.parent do
      guard = guard + 1
      if guard > #list then return nil, "The node hierarchy contains a loop." end
      cur = list[cur.parent]
    end
  end
  doc.nodeList = list
  return list
end

-- Skins as { name, joints = {node indices} }.
function G.skins(doc)
  local out = {}
  for i, s in ipairs(doc.json.skins or {}) do
    local joints = {}
    for _, j in ipairs(s.joints or {}) do joints[#joints + 1] = j + 1 end
    out[i] = { index = i, name = s.name or ("Skin " .. i), joints = joints }
  end
  return out
end

-- The skin with the most joints (nil when the file has none).
function G.mainSkin(doc)
  local best
  for _, s in ipairs(G.skins(doc)) do
    if #s.joints > 0 and (not best or #s.joints > #best.joints) then best = s end
  end
  return best
end

-- Animations ---------------------------------------------------------------

local function usableChannel(a, ch)
  local tgt = ch.target
  if type(tgt) ~= "table" or tgt.node == nil or not PATH_COMPONENTS[tgt.path] then return nil end
  local smp = a.samplers and a.samplers[(ch.sampler or -1) + 1]
  return smp, tgt
end

-- Summary of every animation that moves nodes:
-- { index (1-based), name, channels (count), duration (seconds), tmin }.
function G.animationInfo(doc)
  local list = {}
  for ai, a in ipairs(doc.json.animations or {}) do
    local tmin, tmax, nch = math.huge, -math.huge, 0
    for _, ch in ipairs(a.channels or {}) do
      local smp = usableChannel(a, ch)
      if smp and smp.input ~= nil then
        nch = nch + 1
        local acc = doc.json.accessors and doc.json.accessors[smp.input + 1]
        local lo, hi
        if acc and type(acc.min) == "table" and type(acc.max) == "table" and acc.min[1] and acc.max[1] then
          lo, hi = acc.min[1], acc.max[1]
        else
          local t = G.readAccessor(doc, smp.input)
          if t and t.count > 0 then lo, hi = t.data[1], t.data[t.count] end
        end
        if lo then
          if lo < tmin then tmin = lo end
          if hi > tmax then tmax = hi end
        end
      end
    end
    if nch > 0 then
      local nm = a.name
      if type(nm) ~= "string" or nm == "" then nm = "Animation " .. ai end
      local ok = tmax >= tmin
      list[#list + 1] = {
        index = ai, name = nm, channels = nch,
        tmin = ok and tmin or 0, duration = ok and (tmax - tmin) or 0,
      }
    end
  end
  return list
end

-- Reads one animation completely. Returns
-- { name, tmin, tmax, channels = { {node, path, interp, times, values, nc} } }
-- or nil, message. For CUBICSPLINE, values hold (in-tangent, value,
-- out-tangent) triples per key, exactly as stored in the file.
function G.loadAnimation(doc, animIndex)
  local a = doc.json.animations and doc.json.animations[animIndex]
  if not a then return nil, "Animation " .. tostring(animIndex) .. " does not exist." end
  local nodes, nerr = G.nodes(doc)
  if not nodes then return nil, nerr end

  local out = { name = a.name, tmin = math.huge, tmax = -math.huge, channels = {} }
  if type(out.name) ~= "string" or out.name == "" then out.name = "Animation " .. animIndex end

  for ci, ch in ipairs(a.channels or {}) do
    local smp, tgt = usableChannel(a, ch)
    if smp and smp.input ~= nil and smp.output ~= nil and nodes[tgt.node + 1] then
      local interp = smp.interpolation or "LINEAR"
      if not INTERP[interp] then
        return nil, "Unknown interpolation '" .. tostring(interp) .. "' in channel " .. (ci - 1) .. "."
      end
      local times, e1 = G.readAccessor(doc, smp.input)
      if not times then return nil, e1 end
      local vals, e2 = G.readAccessor(doc, smp.output)
      if not vals then return nil, e2 end
      local nc = PATH_COMPONENTS[tgt.path]
      if times.ncomp ~= 1 or vals.ncomp ~= nc then
        return nil, "Channel " .. (ci - 1) .. " has data of the wrong shape."
      end
      local expect = times.count * ((interp == "CUBICSPLINE") and 3 or 1)
      if vals.count ~= expect or times.count == 0 then
        return nil, "Channel " .. (ci - 1) .. ": key and value counts do not match."
      end
      out.channels[#out.channels + 1] = {
        node = tgt.node + 1, path = tgt.path, interp = interp,
        times = times.data, values = vals.data, nc = nc,
      }
      if times.data[1] < out.tmin then out.tmin = times.data[1] end
      if times.data[times.count] > out.tmax then out.tmax = times.data[times.count] end
    end
  end
  if #out.channels == 0 then
    return nil, "Animation '" .. out.name .. "' has no translation/rotation/scale channels."
  end
  return out
end

return G
