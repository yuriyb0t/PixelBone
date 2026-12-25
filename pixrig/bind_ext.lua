-- Binding+ (0.9.1): opt-in improvements for 'nearest bone' pixel binding.
-- Lives on top of binding.lua; with rig.bindPlus == nil nothing here runs and
-- binding behaves exactly as in 0.9.0.  Never edits Paint Sheet cels.
--
--   1. Surface distance: distance to the capsule surface (axis distance minus
--      the interpolated radius), so a thick upper arm and a thin forearm meet
--      at a fair border.
--   2. Deterministic ties: equal scores go to the lower bone id, no flicker.
--   3. Small details stay whole: a connected same-colour region of at most
--      `region` pixels (eye, button) is bound to one bone (majority vote).
--   4. Border smoothing: a lone pixel surrounded by another bone's pixels
--      joins that bone (removes single-pixel speckles on stair-step borders).
--   5. Lock: snapshot of bone geometry used for the assignment only, so moving
--      bones in Rest afterwards does not re-assign painted pixels.
--   6. Gap closing (0.9.4, render-time, never touches Paint Sheet cels):
--      a. heal: an empty pixel squeezed between two filled pixels (left/right
--         or up/down) or open on one side only is a rotation hole; it takes
--         the neighbours' colour. Two UNRELATED bones are never fused: a 1 px
--         gap between an arm and the torso stays.
--      b. bridge: between two bones that are parent/child, an empty gap of up
--         to `bridge` px is filled from the nearer side. This stands in for
--         the round joint cap a capsule has and closes the wedge at a bend.
local X = {}

X.defaults = { enabled = true, smooth = true, region = 16, heal = true, bridge = 2 }

function X.options(rig)
  local o = rig and rig.bindPlus
  if type(o) ~= "table" or o.enabled == false then return nil end
  return o
end

function X.lockGeometry(rig)
  local lock = {}
  for _, b in ipairs(rig.bones) do
    lock[tostring(b.id)] = { ax = b.ax, ay = b.ay, bx = b.bx, by = b.by, ra = b.ra or 0, rb = b.rb or 0 }
  end
  return lock
end

local function geom(b, lock)
  local g = lock and lock[tostring(b.id)]
  if g then return g end
  return { ax = b.ax, ay = b.ay, bx = b.bx, by = b.by, ra = b.ra or 0, rb = b.rb or 0 }
end

-- Score = distance to capsule surface (lower is better; may be negative).
local function score(x, y, g)
  local dx, dy = g.bx - g.ax, g.by - g.ay
  local len = dx * dx + dy * dy
  local t = 0
  if len > 1e-9 then t = math.max(0, math.min(1, ((x - g.ax) * dx + (y - g.ay) * dy) / len)) end
  local px, py = g.ax + t * dx, g.ay + t * dy
  local d = math.sqrt((x - px) ^ 2 + (y - py) ^ 2)
  return d - (g.ra + (g.rb - g.ra) * t)
end

function X.pick(x, y, bones, lock)
  local winner, best = nil, math.huge
  for _, b in ipairs(bones) do
    local s = score(x, y, geom(b, lock))
    if s < best - 1e-9 or (math.abs(s - best) <= 1e-9 and winner and b.id < winner.id) then
      best, winner = s, b
    end
  end
  return winner
end

-- One pass against single-pixel speckles: a pixel with no same-bone 4-neighbour
-- whose (>=3) other neighbours agree on one bone joins that bone.
function X.smoothPass(assign, w)
  local changes = {}
  for k, own in pairs(assign) do
    local cx = k % w
    local cy = (k - cx) // w
    local nbs = { cx > 0 and k - 1, cx < w - 1 and k + 1, cy > 0 and k - w, k + w }
    local counts, same, total = {}, 0, 0
    for i = 1, 4 do
      local n = nbs[i]
      local nb = n and assign[n]
      if nb then
        total = total + 1
        counts[nb.id] = (counts[nb.id] or 0) + 1
        if nb.id == own.id then same = same + 1 end
      end
    end
    if same == 0 and total >= 3 then
      for id, c in pairs(counts) do
        if c >= 3 then
          for i = 1, 4 do
            local n = nbs[i]
            if n and assign[n] and assign[n].id == id then changes[k] = assign[n]; break end
          end
        end
      end
    end
  end
  for k, b in pairs(changes) do assign[k] = b end
end

-- Returns assign[y*w+x] = bone for every opaque pixel of the image.
function X.assign(im, pos, bones, opts)
  local pc = app.pixelColor
  local w, h = im.width, im.height
  local lock = opts and opts.lock
  local assign, opaque = {}, {}
  for y = 0, h - 1 do
    for x = 0, w - 1 do
      local c = im:getPixel(x, y)
      if pc.rgbaA(c) > 0 then
        local k = y * w + x
        opaque[k] = c
        assign[k] = X.pick(x + pos.x + 0.5, y + pos.y + 0.5, bones, lock)
      end
    end
  end

  -- Small same-colour regions stay whole.
  local maxRegion = tonumber(opts and opts.region) or X.defaults.region
  if maxRegion > 1 then
    local seen = {}
    for y = 0, h - 1 do
      for x = 0, w - 1 do
        local k0 = y * w + x
        if opaque[k0] and not seen[k0] then
          local col, stack, cells = opaque[k0], { k0 }, {}
          seen[k0] = true
          local over = false
          while #stack > 0 do
            local k = table.remove(stack)
            cells[#cells + 1] = k
            if #cells > maxRegion then over = true end
            local cx = k % w
            local cy = (k - cx) // w
            local nb = { cx > 0 and k - 1, cx < w - 1 and k + 1, cy > 0 and k - w, cy < h - 1 and k + w }
            for i = 1, 4 do
              local n = nb[i]
              if n and opaque[n] == col and not seen[n] then seen[n] = true; stack[#stack + 1] = n end
            end
          end
          if not over and #cells > 1 then
            local votes, win, best = {}, nil, 0
            for _, k in ipairs(cells) do
              local b = assign[k]
              votes[b.id] = (votes[b.id] or 0) + 1
            end
            for _, k in ipairs(cells) do
              local b = assign[k]
              local v = votes[b.id]
              if v > best or (v == best and win and b.id < win.id) then best, win = v, b end
            end
            for _, k in ipairs(cells) do assign[k] = win end
          end
        end
      end
    end
  end

  if not opts or opts.smooth ~= false then X.smoothPass(assign,w) end
  return assign
end

-- ---------------------------------------------------------------------------
-- Gap closing on a rendered group image.
--   im   : Image already containing the posed artwork
--   own  : own[y*w+x] = bone id that painted the pixel (nil = empty)
--   post : { heal = bool|nil, bridge = int|nil, linked = {[a]={[b]=true}} }
-- Fills are computed from a snapshot and applied together (no directional bias).
local AXES = { { -1, 0, 1, 0 }, { 0, -1, 0, 1 }, { -1, -1, 1, 1 }, { -1, 1, 1, -1 } }

local function related(post, a, b)
  if a == b then return true end
  local l = post.linked
  return l and l[a] and l[a][b] or false
end

local function bounds(own, w)
  local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
  for k in pairs(own) do
    local x = k % w
    local y = (k - x) // w
    if x < x0 then x0 = x end
    if x > x1 then x1 = x end
    if y < y0 then y0 = y end
    if y > y1 then y1 = y end
  end
  return x0, y0, x1, y1
end

local function applyFills(im, own, fills)
  for k, f in pairs(fills) do
    local x = k % im.width
    local y = (k - x) // im.width
    im:putPixel(x, y, f.color)
    own[k] = f.owner
  end
end

function X.healHoles(im, own, w, h, post)
  local x0, y0, x1, y1 = bounds(own, w)
  if x0 == math.huge then return 0 end
  local total = 0
  for _ = 1, 2 do
    local fills, n = {}, 0
    for y = math.max(0, y0 - 1), math.min(h - 1, y1 + 1) do
      for x = math.max(0, x0 - 1), math.min(w - 1, x1 + 1) do
        local k = y * w + x
        if not own[k] then
          local L = x > 0 and own[k - 1] or nil
          local R = x < w - 1 and own[k + 1] or nil
          local U = y > 0 and own[k - w] or nil
          local D = y < h - 1 and own[k + w] or nil
          local cnt = (L and 1 or 0) + (R and 1 or 0) + (U and 1 or 0) + (D and 1 or 0)
          local ok = false
          if L and R and related(post, L, R) then ok = true end
          if U and D and related(post, U, D) then ok = true end
          if cnt >= 3 then ok = true end
          if ok then
            local srcs = {}
            if L then srcs[#srcs + 1] = k - 1 end
            if R then srcs[#srcs + 1] = k + 1 end
            if U then srcs[#srcs + 1] = k - w end
            if D then srcs[#srcs + 1] = k + w end
            local votes, best, pick = {}, 0, nil
            for _, s in ipairs(srcs) do
              local sx = s % w
              local c = im:getPixel(sx, (s - sx) // w)
              votes[c] = (votes[c] or 0) + 1
              if votes[c] > best then best, pick = votes[c], s end
            end
            local px = pick % w
            fills[k] = { color = im:getPixel(px, (pick - px) // w), owner = own[pick] }
            n = n + 1
          end
        end
      end
    end
    if n == 0 then break end
    applyFills(im, own, fills)
    total = total + n
  end
  return total
end

function X.bridgeJoints(im, own, w, h, post, bridge)
  if bridge < 1 or not post.linked then return 0 end
  local x0, y0, x1, y1 = bounds(own, w)
  if x0 == math.huge then return 0 end
  local fills, n = {}, 0
  for y = math.max(0, y0 - bridge), math.min(h - 1, y1 + bridge) do
    for x = math.max(0, x0 - bridge), math.min(w - 1, x1 + bridge) do
      local k = y * w + x
      if not own[k] then
        for _, ax in ipairs(AXES) do
          local na, nb, ka, kb
          for s = 1, bridge do
            local qx, qy = x + ax[1] * s, y + ax[2] * s
            if qx < 0 or qy < 0 or qx >= w or qy >= h then break end
            local kk = qy * w + qx
            if own[kk] then na, ka = s, kk; break end
          end
          for s = 1, bridge do
            local qx, qy = x + ax[3] * s, y + ax[4] * s
            if qx < 0 or qy < 0 or qx >= w or qy >= h then break end
            local kk = qy * w + qx
            if own[kk] then nb, kb = s, kk; break end
          end
          if ka and kb and own[ka] ~= own[kb] and related(post, own[ka], own[kb]) then
            local src = (na <= nb) and ka or kb
            local sx = src % w
            fills[k] = { color = im:getPixel(sx, (src - sx) // w), owner = own[src] }
            n = n + 1
            break
          end
        end
      end
    end
  end
  applyFills(im, own, fills)
  return n
end

-- Options object stored on a prepared group (nil when Binding+ is off).
function X.postOptions(plus, linked)
  if not plus then return nil end
  local bridge = tonumber(plus.bridge)
  if bridge == nil then bridge = X.defaults.bridge end
  bridge = math.max(0, math.min(6, math.floor(bridge)))
  local heal = plus.heal ~= false
  if not heal and bridge == 0 then return nil end
  return { heal = heal, bridge = bridge, linked = linked }
end

function X.closeGaps(im, own, w, h, post)
  if not post or not next(own) then return 0 end
  local n = 0
  -- Bridge first so a joint gap is closed from real bone pixels, then heal the
  -- speckles that rotation leaves inside each piece.
  if (post.bridge or 0) > 0 then n = n + X.bridgeJoints(im, own, w, h, post, post.bridge) end
  if post.heal ~= false then n = n + X.healHoles(im, own, w, h, post) end
  return n
end

return X
