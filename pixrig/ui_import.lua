-- "PixRig Import" window (PB-070): loads a .glb, projects its skeleton
-- animation with an adjustable camera and turns it into a new rig animation.
--
-- Two floating dialogs, like the other PixelBone windows:
--   * the import window (file, clip, camera sliders, preview, Import button);
--   * "Bone mapping" (one pair of drop-downs per rig bone), opened on demand.
-- The preview animation is a temporary table; rig.anims is only touched by the
-- Import button, after ctx.pushUndo().
--
-- ctx = { rig, sprite, pushUndo, onImported(anim), status(text), onclose() }

local Glb = require("pixrig.glb")
local Clip = require("pixrig.clip")
local Retarget = require("pixrig.retarget")
local Skin = require("pixrig.skin")

local M = {}

local STRIP_H = 22                    -- frame strip at the bottom of the preview
local MAX_FRAMES = 500                -- same limit as the main Timeline
local NONE = "(none)"

local COL = {
  bg     = Color{ r = 34,  g = 34,  b = 38 },
  panel  = Color{ r = 46,  g = 46,  b = 52 },
  border = Color{ r = 120, g = 120, b = 130 },
  bone3d = Color{ r = 150, g = 190, b = 255 },
  mapped = Color{ r = 255, g = 200, b = 60 },
  joint  = Color{ r = 235, g = 235, b = 240 },
  bone2d = Color{ r = 190, g = 225, b = 255 },
  text   = Color{ r = 235, g = 235, b = 240 },
  quiet  = Color{ r = 150, g = 150, b = 160 },
  cell   = Color{ r = 58,  g = 58,  b = 64 },
  cur    = Color{ r = 90,  g = 140, b = 220 },
  side   = Color{ r = 38,  g = 39,  b = 46 },
}

local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end

local function deepcopy(t)
  if type(t) ~= "table" then return t end
  local r = {}
  for k, v in pairs(t) do r[k] = deepcopy(v) end
  return r
end

-- Aseprite's console shows only the first line of an error: show it all.
local function showError(err)
  local lines = {}
  for l in tostring(err):gmatch("[^\r\n]+") do
    lines[#lines + 1] = l
    if #lines >= 14 then break end
  end
  pcall(print, tostring(err))
  pcall(function() app.alert{ title = "PixRig Import error", text = lines } end)
end

local function line(ctx, x1, y1, x2, y2, color, w)
  ctx.color = color
  ctx.strokeWidth = w or 1
  ctx:beginPath()
  ctx:moveTo(x1, y1)
  ctx:lineTo(x2, y2)
  ctx:stroke()
end

-- Reads a whole file as bytes. Returns data, or nil, message.
local function readFile(path)
  if type(path) ~= "string" or path == "" then return nil, "Choose a .glb file first." end
  local ok, f, ferr = pcall(io.open, path, "rb")
  if not ok or not f then
    return nil, "Could not open the file. If Aseprite asked for permission to read files, "
      .. "allow it and press Load again. (" .. tostring(ok and ferr or f) .. ")"
  end
  local size = f:seek("end")
  if size and size > Glb.MAX_BYTES then
    f:close()
    return nil, "The file is larger than 100 MB; refusing to load it."
  end
  f:seek("set", 0)
  local data = f:read("a")
  f:close()
  if not data then return nil, "The file could not be read." end
  return data
end

-- Opens the import window. Returns a handle { close = fn } or nil.
function M.open(ctx)
  local rig = ctx.rig
  local function status(t) if ctx.status then ctx.status(t) end end

  local s = {
    doc = nil, clip = nil, animIdx = nil, clipByLabel = {},
    mapping = {}, mapReport = nil, autoFollow = true,
    result = nil, report = nil, err = nil, dirty = true,
    frame = 1, playing = false, timer = nil, scrub = false,
    p = { yaw = 0, pitch = 0, roll = 0, flip = false, scale = Retarget.fitScale(rig),
          mode = "absolute", keep = false, first = 1, last = 1, fps = 30, heightRest = false, keepHeight = true },
    paintErr = nil, skinImg = nil, skinKey = nil, offY = nil, offKey = nil,
    -- control values (the window is one owner-drawn canvas, like the main one)
    u = { file = "", name = "", clipLabels = {}, clipLabel = nil,
          yaw = 0, pitch = 0, roll = 0, flip = false, scale = Retarget.fitScale(rig),
          mode = "Absolute", keep = false, hrest = false, first = 1, last = 1, fps = 30, kh = true },
    info1 = "Choose a .glb (Mixamo / Blender export with an animation).", info2 = "",
    scroll = 0, contentH = 0, hits = {}, rects = {},
  }

  local dlg, mdlg
  local repaint, recompute
  local wrap

  ------------------------------------------------------------- parameters
  local function readParams()
    local d = s.u
    local p = s.p
    p.yaw = clamp(math.floor(tonumber(d.yaw) or 0), -180, 180)
    p.pitch = clamp(math.floor(tonumber(d.pitch) or 0), -60, 60)
    p.roll = clamp(math.floor(tonumber(d.roll) or 0), -30, 30)
    p.flip = d.flip and true or false
    p.scale = math.max(1, tonumber(d.scale) or p.scale)
    p.mode = (type(d.mode) == "string" and d.mode:sub(1, 3) == "Rel") and "relative" or "absolute"
    p.keep = d.keep and true or false
    p.heightRest = d.hrest and true or false
    p.keepHeight = d.kh ~= false
    local n = s.clip and s.clip.frames or 1
    p.first = clamp(math.floor(tonumber(d.first) or 1), 1, n)
    p.last = clamp(math.floor(tonumber(d.last) or n), p.first, n)
    s.capped = false
    if p.last - p.first + 1 > MAX_FRAMES then
      p.last = p.first + MAX_FRAMES - 1
      s.capped = true
    end
    d.yaw, d.pitch, d.roll, d.first, d.last = p.yaw, p.pitch, p.roll, p.first, p.last
    d.scale = p.scale
  end

  local function camera()
    local p = s.p
    return { yaw = p.yaw, pitch = p.pitch, roll = p.roll, flip = p.flip, scale = p.scale, keepHeight = p.keepHeight }
  end

  local function updateLabels()
    local p = s.p
    if s.clip then
      s.info1 = (string.format("%d frames @ %d fps | height from %s%s",
        s.clip.frames, s.clip.fps, s.clip.heightMethod == "head-foot" and "head to foot" or
        (s.clip.heightMethod == "bbox" and "joint extent" or "default"),
        s.clip.truncated and " | TRUNCATED" or ""))
      local mapped = s.report and s.report.mapped
      local un = s.mapReport and #s.mapReport.unmatched or 0
      local txt = string.format("Mapping: %s | %s bones mapped, %d rig bones without a joint",
        s.autoFollow and "auto" or "manual", tostring(mapped or "?"), un)
      if s.err then txt = s.err end
      s.info2 = txt
    end
  end

  repaint = function()
    if dlg then dlg:repaint() end
  end

  -------------------------------------------------------------- mapping
  local function jointOptions()
    local o = { NONE }
    if s.clip then
      for _, j in ipairs(s.clip.joints) do o[#o + 1] = j.name end
    end
    return o
  end

  local function syncMappingWidgets()
    if not mdlg then return end
    s.syncing = true
    for _, b in ipairs(rig.bones) do
      local m = s.mapping[b.id]
      if m and b.group ~= 0 then
        pcall(function()
          mdlg:modify{ id = "mh" .. b.id, option = (m.head ~= "" and m.head) or NONE }
          mdlg:modify{ id = "mt" .. b.id, option = (m.tail ~= "" and m.tail) or NONE }
        end)
      end
    end
    s.syncing = false
  end

  local function autoMap()
    if not s.clip then return end
    s.mapping, s.mapReport = Retarget.autoMap(rig, s.clip, camera())
    s.autoFollow = true
    syncMappingWidgets()
  end

  local function openMapping()
    if not s.clip then status("Load a GLB first."); return end
    if mdlg then return end
    mdlg = Dialog{ title = "PixRig Import - Bone mapping", onclose = function() mdlg = nil end }
    if not mdlg then status("Native dialog is not available."); return end
    local opts = jointOptions()
    mdlg:label{ text = "Rig bone -> source joint (head -> tail). Changing a row switches to manual mapping." }
    mdlg:newrow()
    for _, b in ipairs(rig.bones) do
      if b.group ~= 0 then
        local m = s.mapping[b.id] or { head = "", tail = "" }
        local id = b.id
        mdlg:label{ text = b.name }
        mdlg:combobox{ id = "mh" .. id, options = opts, option = (m.head ~= "" and m.head) or NONE,
          onchange = function()
            if s.syncing then return end
            local v = mdlg.data["mh" .. id]
            s.mapping[id] = s.mapping[id] or { head = "", tail = "" }
            s.mapping[id].head = (v == NONE) and "" or v
            s.autoFollow = false
            s.dirty = true
            pcall(updateLabels)
            repaint()
          end }
        mdlg:combobox{ id = "mt" .. id, options = opts, option = (m.tail ~= "" and m.tail) or NONE,
          onchange = function()
            if s.syncing then return end
            local v = mdlg.data["mt" .. id]
            s.mapping[id] = s.mapping[id] or { head = "", tail = "" }
            s.mapping[id].tail = (v == NONE) and "" or v
            s.autoFollow = false
            s.dirty = true
            pcall(updateLabels)
            repaint()
          end }
        mdlg:newrow()
      end
    end
    mdlg:button{ text = "Auto-map", onclick = function()
      autoMap(); s.dirty = true; updateLabels(); repaint()
    end }
    mdlg:button{ text = "Close", onclick = function() mdlg:close() end }
    mdlg:show{ wait = false }
  end

  ----------------------------------------------------------------- clip
  local function stopPlay()
    s.playing = false
    if s.timer then pcall(function() s.timer:stop() end) end
  end

  local function buildClip()
    if not s.doc or not s.animIdx then return end
    stopPlay()
    local c, err = Clip.build(s.doc, s.animIdx, { fps = s.p.fps, heightFrom = s.p.heightRest and "rest" or "first" })
    if not c then
      s.clip = nil
      s.err = err
      status(err)
      s.info1 = tostring(err)
      s.dirty = true
      repaint()
      return
    end
    s.clip, s.err = c, nil
    s.frame = 1
    s.u.first = 1
    s.u.last = math.min(c.frames, MAX_FRAMES)
    readParams()
    autoMap()
    s.dirty = true
    updateLabels()
    repaint()
  end

  local function loadFile()
    local data, err = readFile(s.u.file)
    if not data then
      status(err)
      app.alert{ title = "PixRig Import", text = err }
      return
    end
    local doc, perr = Glb.parse(data)
    data = nil
    if not doc then
      status(perr)
      app.alert{ title = "PixRig Import", text = perr }
      return
    end
    s.doc = doc
    s.clipByLabel = {}
    local labels = {}
    for _, a in ipairs(doc.animations) do
      local label = string.format("%d: %s (%.1f s)", a.index, a.name, a.duration)
      labels[#labels + 1] = label
      s.clipByLabel[label] = a.index
    end
    s.animIdx = doc.animations[1].index
    s.u.clipLabels, s.u.clipLabel = labels, labels[1]
    s.p.fps = clamp(math.floor(tonumber(s.u.fps) or 30), 1, 60)
    buildClip()
    status(string.format("Loaded %d animation(s). Pick a camera angle, then Import.", #doc.animations))
  end

  recompute = function()
    s.dirty = false
    s.result, s.report, s.err = nil, nil, nil
    s.skinImg, s.skinKey, s.offKey = nil, nil, nil
    if not s.clip then return end
    local p = s.p
    local res, rep = Retarget.retarget(rig, s.clip, {
      cam = camera(), mapping = s.mapping, mode = p.mode, keepEvery = p.keep,
      firstFrame = p.first, lastFrame = p.last,
    })
    if not res then
      s.err = rep
      return
    end
    s.result, s.report = res, rep
    if s.frame > res.frames then s.frame = res.frames end
    if s.frame < 1 then s.frame = 1 end
  end

  -- Called by every control that changes the result.
  local function changed()
    readParams()
    if s.autoFollow and s.clip then
      s.mapping, s.mapReport = Retarget.autoMap(rig, s.clip, camera())
      syncMappingWidgets()
    end
    s.dirty = true
    updateLabels()
    repaint()
  end

  ------------------------------------------------------------- preview
  local function startPlay()
    if s.playing then return end
    if not s.result then
      status(s.err or "Nothing to play: load a .glb and make sure the rig has bones.")
      return
    end
    s.playing = true
    local ok = pcall(function()
      if s.timer then s.timer:stop() end
      s.timer = Timer{
        interval = 1 / math.max(1, s.p.fps),
        ontick = function()
          if s.playing and s.result then
            s.frame = (s.frame % s.result.frames) + 1
            repaint()
          end
        end,
      }
      s.timer:start()
    end)
    if not ok then
      s.playing = false
      status("Playback needs Timer support, which this Aseprite build lacks.")
      return
    end
  end

  local function paintSource(gc, x0, w, h)
    local clip = s.clip
    if not clip then
      gc.color = COL.quiet
      gc:fillText("Load a .glb file", x0 + 12, 30)
      return
    end
    local p = s.p
    local S = (h - STRIP_H - 40) * 0.9
    local pcam = { yaw = p.yaw, pitch = p.pitch, roll = p.roll, flip = p.flip, scale = S, keepHeight = p.keepHeight }
    local f = (s.result and (p.first + s.frame - 1)) or p.first
    local P = Retarget.projectFrame(pcam, clip, f)
    local key = table.concat({ p.yaw, p.pitch, p.roll, tostring(p.flip), p.first, tostring(p.keepHeight) }, ":")
    if s.offKey ~= key then
      local P0 = Retarget.projectFrame(pcam, clip, p.first)
      local lo, hi = math.huge, -math.huge
      for _, q in ipairs(P0) do
        if q[2] < lo then lo = q[2] end
        if q[2] > hi then hi = q[2] end
      end
      s.offY = (h - STRIP_H) / 2 + 8 - (lo + hi) / 2
      s.offKey = key
    end
    local pel = clip.byName.Hips or clip.byName.Pelvis or 1
    local offX = x0 + w / 2 - P[pel][1]
    local offY = s.offY
    for i, j in ipairs(clip.joints) do
      if j.parent > 0 then
        line(gc, P[j.parent][1] + offX, P[j.parent][2] + offY, P[i][1] + offX, P[i][2] + offY, COL.bone3d, 1)
      end
    end
    if s.result then
      for _, b in ipairs(rig.bones) do
        local m = s.mapping[b.id]
        local hi_, ti = m and clip.byName[m.head], m and clip.byName[m.tail]
        if hi_ and ti and m.head ~= "" and m.tail ~= "" then
          line(gc, P[hi_][1] + offX, P[hi_][2] + offY, P[ti][1] + offX, P[ti][2] + offY, COL.mapped, 2)
        end
      end
    end
    gc.color = COL.joint
    for i = 1, #clip.joints do
      gc:fillRect(Rectangle(math.floor(P[i][1] + offX) - 1, math.floor(P[i][2] + offY) - 1, 3, 3))
    end
  end

  local function paintRig(gc, x0, w, h)
    local res = s.result
    if not res then
      gc.color = COL.quiet
      if not s.err then
        gc:fillText("Nothing to preview yet", x0 + 12, 30)
        return
      end
      gc:fillText("No result:", x0 + 12, 30)
      local ly = 48
      for i, l in ipairs(wrap(s.err, w - 24)) do
        if i > 6 then break end
        gc:fillText(l, x0 + 12, ly); ly = ly + 16
      end
      if #rig.bones == 0 then
        ly = ly + 8
        for i, l in ipairs(wrap("Create a skeleton first: close this window, then press 'Create humanoid skeleton' in the PixelBone window (or draw bones). Then open the import again.", w - 24)) do
          if i > 6 then break end
          gc:fillText(l, x0 + 12, ly); ly = ly + 16
        end
      end
      return
    end
    local sw, sh = ctx.sprite.width, ctx.sprite.height
    local z = math.min((w - 12) / sw, (h - STRIP_H - 28) / sh)
    if z >= 1 then z = math.floor(z) else z = math.max(0.25, z) end
    local dx = math.floor(x0 + (w - sw * z) / 2)
    local dy = math.floor(22 + ((h - STRIP_H - 28) - sh * z) / 2)
    local posed = rig:pose(res, s.frame)
    local key = rig.rev .. ":" .. tostring(s.resKey) .. ":" .. s.frame
    gc.color = COL.panel
    gc:fillRect(Rectangle(dx, dy, math.max(1, math.floor(sw * z)), math.max(1, math.floor(sh * z))))
    if s.skinKey ~= key then
      local r = Skin.render(rig, sw, sh, posed)
      local img = Image(sw, sh)
      local function paint(mask, c)
        local px = app.pixelColor.rgba(c.r, c.g, c.b, 255)
        for idx in pairs(mask) do
          local i = idx - 1
          img:putPixel(i % sw, i // sw, px)
        end
      end
      if r.outline then paint(r.outline, rig.outlineColor) end
      for _, g in ipairs(rig.groups) do paint(r.masks[g.id], g.color) end
      s.skinImg, s.skinKey = img, key
    end
    gc:drawImage(s.skinImg, Rectangle(0, 0, sw, sh), Rectangle(dx, dy, math.max(1, math.floor(sw * z)), math.max(1, math.floor(sh * z))))
    gc.color = COL.border
    gc.strokeWidth = 1
    gc:strokeRect(Rectangle(dx, dy, math.max(1, math.floor(sw * z)), math.max(1, math.floor(sh * z))))
    for _, b in ipairs(posed) do
      if b.group ~= 0 then
        line(gc, dx + b.ax * z, dy + b.ay * z, dx + b.bx * z, dy + b.by * z, COL.bone2d, 1)
      end
    end
  end

  local function paintStrip(gc, x0, W, H)
    local res = s.result
    local y = H - STRIP_H
    gc.color = COL.bg
    gc:fillRect(Rectangle(x0, y, W, STRIP_H))
    if not res then return end
    local n = res.frames
    local cw = W / n
    for f = 1, n do
      local x = x0 + math.floor((f - 1) * cw)
      local w = math.max(1, math.floor(f * cw) - x - 1)
      gc.color = (f == s.frame) and COL.cur or COL.cell
      gc:fillRect(Rectangle(x, y + 2, w, STRIP_H - 4))
    end
    gc.color = COL.text
    gc:fillText(string.format("frame %d / %d  (drag to scrub)", s.frame, n), x0 + 6, y + 5)
  end

  local function scrubTo(x, W)
    if not s.result then return end
    local n = s.result.frames
    s.frame = clamp(math.floor(x / (W / n)) + 1, 1, n)
    repaint()
  end

  ---------------------------------------------------------------- import
  local function autoName()
    local base = s.clip and s.clip.name or "Imported"
    return string.format("%s (yaw %d)", base, s.p.yaw)
  end

  local function doImport()
    if not s.clip then status("Load a .glb file first."); return end
    readParams()
    recompute()
    if not s.result then
      status(s.err or "Nothing to import.")
      app.alert{ title = "PixRig Import", text = s.err or "Nothing to import." }
      return
    end
    local res = s.result
    local name = s.u.name
    if type(name) ~= "string" or name == "" then name = autoName() end
    ctx.pushUndo()
    local a = rig:addAnim(name)
    a.frames, a.fps, a.interp = res.frames, res.fps, "linear"
    a.keys = deepcopy(res.keys)
    rig:touch()
    if ctx.onImported then ctx.onImported(a) end
    local msg = string.format("Imported '%s': %d frame(s), %d key(s).", a.name, res.frames, s.report.keysAfter)
    if s.report and #s.report.unmapped > 0 then
      msg = msg .. string.format(" %d rig bone(s) not animated.", #s.report.unmapped)
    end
    status(msg)
    s.info2 = msg
  end

  ---------------------------------------------------------------- dialog
  -- Wraps a callback so a failure shows the full error instead of a
  -- one-line console message.
  local function guard(fn)
    return function(...)
      local ok, err = xpcall(fn, debug.traceback or tostring, ...)
      if not ok then showError(err) end
    end
  end

  local closed = false
  local function closeAll()
    if closed then return end
    closed = true
    stopPlay()
    if mdlg then
      local m = mdlg
      mdlg = nil
      pcall(function() m:close() end)
    end
    if ctx.onclose then ctx.onclose() end
  end

  ---------------------------------------------------------- window layout
  -- One owner-drawn canvas the size of the main PixelBone window (same sizing
  -- rule), so it fits wherever the main window fits. Left: scrolling controls.
  -- Right: preview + frame strip + action bar. Text input goes through short
  -- native dialogs, exactly like the main window does.
  local function workspaceSize()
    local w, h = 980, 600
    pcall(function()
      local b = app.window and app.window.bounds
      if b and b.width and b.height then
        local sc = math.max(1, tonumber(app.uiScale) or 1)
        w = math.max(560, math.min(1020, math.floor((b.width - 145) / sc)))
        h = math.max(330, math.min(625, math.floor((b.height - 145) / sc)))
      end
    end)
    return w, h
  end
  local UI_W, UI_H = workspaceSize()
  local LEFT_W = math.max(240, math.floor(UI_W * 0.335))
  local BAR_H = 64
  local PH = UI_H - BAR_H
  local RX = LEFT_W + 1
  local RW = UI_W - RX
  local PAD, ROW = 8, 26
  local PW = LEFT_W - 2 * PAD

  local function addHit(id, x, y, w, h, fn, kind, extra)
    local r = { id = id, x = x, y = y, w = w, h = h, fn = fn, kind = kind, extra = extra }
    -- Left-panel controls scrolled out of view are not clickable.
    if x < LEFT_W and (y + h <= 0 or y >= UI_H) then return end
    s.hits[#s.hits + 1] = r
    s.rects[id] = r
  end

  local function text(gc, t, x, y, color)
    gc.color = color or COL.text
    gc:fillText(tostring(t), math.floor(x), math.floor(y))
  end

  wrap = function(t, width)
    local per = math.max(8, math.floor(width / 7))
    local out = {}
    for para in tostring(t or ""):gmatch("[^\n]+") do
      local line_ = ""
      for word in para:gmatch("%S+") do
        if #line_ > 0 and #line_ + 1 + #word > per then
          out[#out + 1] = line_
          line_ = word
        else
          line_ = (#line_ > 0) and (line_ .. " " .. word) or word
        end
      end
      if #line_ > 0 then out[#out + 1] = line_ end
    end
    return out
  end

  local function short(t, width)
    t = tostring(t or "")
    local n = math.max(4, math.floor(width / 7))
    if #t > n then return "..." .. t:sub(#t - n + 4) end
    return t
  end

  local function button(gc, id, label, x, y, w, h, fn, active)
    gc.color = active and COL.cur or COL.cell
    gc:fillRect(Rectangle(x, y, w, h))
    gc.color = COL.border
    gc.strokeWidth = 1
    gc:strokeRect(Rectangle(x, y, w, h))
    text(gc, label, x + math.max(4, math.floor((w - #label * 7) / 2)), y + math.floor((h - 11) / 2))
    addHit(id, x, y, w, h, fn, "button")
  end

  local function checkbox(gc, id, label, x, y, on, fn)
    gc.color = on and COL.cur or COL.cell
    gc:fillRect(Rectangle(x, y + 5, 12, 12))
    gc.color = COL.border
    gc.strokeWidth = 1
    gc:strokeRect(Rectangle(x, y + 5, 12, 12))
    text(gc, label, x + 20, y + 5)
    addHit(id, x, y, 20 + #label * 7 + 4, ROW - 4, fn, "check")
  end

  local function slider(gc, id, x, y, w, lo, hi, val)
    gc.color = COL.cell
    gc:fillRect(Rectangle(x, y + 8, w, 5))
    local t = (val - lo) / (hi - lo)
    local hx = x + math.floor(t * (w - 8))
    gc.color = COL.cur
    gc:fillRect(Rectangle(x, y + 8, math.max(0, hx - x), 5))
    gc.color = COL.text
    gc:fillRect(Rectangle(hx, y + 3, 8, 15))
    addHit(id, x, y, w, 20, nil, "slider", { lo = lo, hi = hi })
  end

  local function promptNumber(title, initial, cb)
    local ed = Dialog{ title = "PixRig Import - " .. title }
    if not ed then status("Native input dialog is not available."); return end
    ed:number{ id = "value", text = tostring(initial), decimals = 0 }
    ed:button{ text = "Apply", onclick = function()
      local v = tonumber(ed.data.value)
      ed:close()
      if v then guard(cb)(v) end
    end }
    ed:button{ text = "Cancel", onclick = function() ed:close() end }
    ed:show{ wait = false }
  end

  local function promptText(title, initial, cb)
    local ed = Dialog{ title = "PixRig Import - " .. title }
    if not ed then status("Native input dialog is not available."); return end
    ed:entry{ id = "value", text = tostring(initial or "") }
    ed:button{ text = "Apply", onclick = function()
      local v = ed.data.value
      ed:close()
      guard(cb)(v)
    end }
    ed:button{ text = "Cancel", onclick = function() ed:close() end }
    ed:show{ wait = false }
  end

  -- [-] value [+] row; clicking the value types an exact number.
  local function stepper(gc, id, label, x, y, w, val, lo, hi, set)
    text(gc, label, x, y + 6)
    local bw, vw = 24, 54
    local px = x + w - bw
    local vx = px - vw - 2
    local mx = vx - bw - 2
    button(gc, id .. "-", "-", mx, y + 1, bw, ROW - 4, function() set(clamp(val - 1, lo, hi)) end)
    gc.color = COL.panel
    gc:fillRect(Rectangle(vx, y + 1, vw, ROW - 4))
    local vs = tostring(math.floor(val))
    text(gc, vs, vx + math.max(3, math.floor((vw - #vs * 7) / 2)), y + 6)
    addHit(id, vx, y + 1, vw, ROW - 4, function()
      promptNumber(label, math.floor(val), function(v) set(clamp(math.floor(v), lo, hi)) end)
    end, "button")
    button(gc, id .. "+", "+", px, y + 1, bw, ROW - 4, function() set(clamp(val + 1, lo, hi)) end)
  end

  ------------------------------------------------------------- actions
  local function setU(key, v)
    s.u[key] = v
    changed()
  end

  local function setFps(v)
    v = clamp(math.floor(v), 1, 60)
    if v ~= s.p.fps then
      s.u.fps, s.p.fps = v, v
      if s.clip then buildClip() else repaint() end
    else
      s.u.fps = v
      repaint()
    end
  end

  local function pickFile()
    local fd = Dialog{ title = "PixRig Import - Open GLB" }
    if not fd then status("Native file dialog is not available."); return end
    fd:file{ id = "file", title = "Open GLB animation", open = true,
             filename = s.u.file or "", filetypes = { "glb" } }
    fd:button{ id = "fileload", text = "Load", onclick = function()
      s.u.file = fd.data.file or ""
      fd:close()
      guard(loadFile)()
      repaint()
    end }
    fd:button{ text = "Cancel", onclick = function() fd:close() end }
    fd:show{ wait = false }
  end

  local function cycleClip(delta)
    local labels = s.u.clipLabels
    if not s.doc or #labels < 2 then return end
    local idx = 1
    for i, l in ipairs(labels) do if l == s.u.clipLabel then idx = i end end
    idx = ((idx - 1 + delta) % #labels) + 1
    s.u.clipLabel = labels[idx]
    local ai = s.clipByLabel[s.u.clipLabel]
    if ai and ai ~= s.animIdx then
      s.animIdx = ai
      buildClip()
    end
    repaint()
  end

  --------------------------------------------------------------- painting
  local function paintLeft(gc)
    gc.color = COL.side
    gc:fillRect(Rectangle(0, 0, LEFT_W, UI_H))
    local x, y = PAD, PAD - s.scroll
    local function section(title)
      text(gc, title, x, y + 2, COL.quiet)
      gc.color = COL.border
      gc:fillRect(Rectangle(x + #title * 7 + 6, y + 8, PW - #title * 7 - 6, 1))
      y = y + 20
    end
    local u, p = s.u, s.p

    section("File")
    button(gc, "choose", "Choose GLB file...", x, y, PW, ROW - 2, guard(pickFile))
    y = y + ROW
    local fname = (u.file ~= "" and u.file:match("[^/\\]+$")) or "no file loaded"
    text(gc, short(fname, PW), x, y, COL.quiet)
    y = y + 16
    for i, l in ipairs(wrap(s.info1, PW)) do
      if i <= 3 then text(gc, l, x, y, COL.quiet); y = y + 14 end
    end
    y = y + 6

    section("Clip")
    if #u.clipLabels > 0 then
      button(gc, "clip-", "<", x, y, 24, ROW - 2, guard(function() cycleClip(-1) end))
      button(gc, "clip+", ">", x + PW - 24, y, 24, ROW - 2, guard(function() cycleClip(1) end))
      text(gc, short(u.clipLabel or "", PW - 64), x + 32, y + 6)
    else
      text(gc, "(load a file first)", x, y + 6, COL.quiet)
    end
    y = y + ROW
    stepper(gc, "fps", "FPS", x, y, PW, u.fps, 1, 60, guard(setFps))
    y = y + ROW
    checkbox(gc, "hrest", "Height from rest pose", x, y, u.hrest, guard(function()
      s.u.hrest = not s.u.hrest
      readParams()
      buildClip()
    end))
    y = y + ROW + 4

    section("Camera (changes the 2D result)")
    text(gc, string.format("Yaw %d  (%s)", p.yaw, Retarget.yawLabel(p.yaw)), x, y)
    y = y + 15
    slider(gc, "yaw", x, y, PW, -180, 180, p.yaw)
    y = y + 20
    text(gc, "-90 Left | 0 Front | +90 Right | 180 Back", x, y, COL.quiet)
    y = y + 15
    text(gc, string.format("Pitch %d  (+ = from above, 0..35 is best)", p.pitch), x, y)
    y = y + 15
    slider(gc, "pitch", x, y, PW, -60, 60, p.pitch)
    y = y + 20
    text(gc, string.format("Roll %d", p.roll), x, y)
    y = y + 15
    slider(gc, "roll", x, y, PW, -30, 30, p.roll)
    y = y + 22
    checkbox(gc, "flip", "Flip horizontally", x, y, u.flip, guard(function() setU("flip", not s.u.flip) end))
    y = y + ROW
    checkbox(gc, "kh", "Keep height (no squash by pitch)", x, y, u.kh ~= false, guard(function() setU("kh", not (s.u.kh ~= false)) end))
    y = y + ROW

    stepper(gc, "scale", "Scale (px)", x, y, PW, u.scale, 1, 4096, guard(function(v) setU("scale", v) end))
    y = y + ROW
    button(gc, "fit", "Fit to rig height", x, y, PW, ROW - 2, guard(function()
      s.u.scale = Retarget.fitScale(rig)
      changed()
    end))
    y = y + ROW + 6

    section("Retarget")
    button(gc, "mode", "Mode: " .. u.mode, x, y, PW, ROW - 2, guard(function()
      setU("mode", (s.u.mode == "Absolute") and "Relative to 3D rest pose" or "Absolute")
    end))
    y = y + ROW
    checkbox(gc, "keep", "Keep every frame", x, y, u.keep, guard(function() setU("keep", not s.u.keep) end))
    y = y + ROW
    local nmax = s.clip and s.clip.frames or 1
    stepper(gc, "first", "Frames from", x, y, PW, u.first, 1, nmax, guard(function(v) setU("first", v) end))
    y = y + ROW
    stepper(gc, "last", "to", x, y, PW, u.last, 1, nmax, guard(function(v) setU("last", v) end))
    y = y + ROW
    local half = math.floor((PW - 6) / 2)
    button(gc, "automap", "Auto-map bones", x, y, half, ROW - 2, guard(function()
      readParams(); autoMap(); s.dirty = true; updateLabels(); repaint()
    end))
    button(gc, "mapping", "Mapping...", x + half + 6, y, half, ROW - 2, guard(openMapping))
    y = y + ROW + 4
    for i, l in ipairs(wrap(s.info2, PW)) do
      if i <= 4 then text(gc, l, x, y, COL.quiet); y = y + 14 end
    end
    if Retarget.isFrontBack(p.yaw) then
      y = y + 4
      for _, l in ipairs(wrap("Front/back view: the stride runs along the camera, so bone angles barely change. Try Yaw 30-60 or 120-150.", PW)) do
        text(gc, l, x, y, COL.quiet); y = y + 14
      end
    end
    y = y + PAD

    s.contentH = y + s.scroll
    local maxScroll = math.max(0, s.contentH - UI_H)
    if s.scroll > maxScroll then s.scroll = maxScroll end
    if maxScroll > 0 then
      local th = math.max(20, math.floor(UI_H * UI_H / s.contentH))
      local ty = math.floor((UI_H - th) * s.scroll / maxScroll)
      gc.color = COL.cell
      gc:fillRect(Rectangle(LEFT_W - 4, ty, 3, th))
    end
    gc.color = COL.border
    gc:fillRect(Rectangle(LEFT_W - 1, 0, 1, UI_H))
  end

  local function paintBar(gc)
    local y = PH
    gc.color = COL.side
    gc:fillRect(Rectangle(RX, y, RW, BAR_H))
    local x = RX + PAD
    local by = y + 6
    button(gc, "play", s.playing and "Stop" or "Play", x, by, 70, ROW - 2, guard(function()
      if s.playing then stopPlay() else startPlay() end
      repaint()
    end), s.playing)
    local closeW, impW = 70, 150
    local nx = x + 70 + 8
    local nw = RW - PAD * 2 - 70 - closeW - impW - 24
    gc.color = COL.panel
    gc:fillRect(Rectangle(nx, by, nw, ROW - 2))
    gc.color = COL.border
    gc:strokeRect(Rectangle(nx, by, nw, ROW - 2))
    local nm = (s.u.name ~= "") and s.u.name or "name: auto (click to type)"
    text(gc, short(nm, nw - 10), nx + 6, by + 6, (s.u.name ~= "") and COL.text or COL.quiet)
    addHit("name", nx, by, nw, ROW - 2, guard(function()
      promptText("Animation name", s.u.name, function(v) s.u.name = tostring(v or ""); repaint() end)
    end), "button")
    button(gc, "import", "Import as animation", nx + nw + 8, by, impW, ROW - 2, guard(doImport))
    button(gc, "close", "Close", nx + nw + 8 + impW + 8, by, closeW, ROW - 2, function() dlg:close() end)
    local hint = "Empty name = \"<clip> (yaw N)\". Import adds a new animation; Undo removes it."
    text(gc, short(hint, RW - 2 * PAD), x, y + 38, COL.quiet)
  end

  local function onpaint(ev)
    local ok, err = pcall(function()
      if s.dirty then recompute() end
      local gc = ev.context
      s.hits, s.rects = {}, {}
      gc.color = COL.bg
      gc:fillRect(Rectangle(0, 0, gc.width, gc.height))
      local half = math.floor(RW / 2)
      gc.color = COL.panel
      gc:fillRect(Rectangle(RX, 0, half - 2, PH - STRIP_H))
      gc:fillRect(Rectangle(RX + half + 2, 0, RW - half - 2, PH - STRIP_H))
      text(gc, "3D skeleton (this camera)", RX + 8, 6)
      text(gc, "2D rig (retargeted)", RX + half + 10, 6)
      paintSource(gc, RX, half, PH)
      paintRig(gc, RX + half, RW - half, PH)
      paintStrip(gc, RX, RW, PH)
      paintBar(gc)
      paintLeft(gc)
    end)
    if not ok and s.paintErr ~= tostring(err) then
      s.paintErr = tostring(err)
      showError(err)
    end
  end

  ------------------------------------------------------------- mouse
  local function hitAt(x, y)
    for i = #s.hits, 1, -1 do
      local r = s.hits[i]
      if x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h then return r end
    end
  end

  local function dragSlider(r, x)
    local lo, hi = r.extra.lo, r.extra.hi
    local t = clamp((x - r.x - 4) / math.max(1, r.w - 8), 0, 1)
    s.u[r.id] = math.floor(lo + t * (hi - lo) + 0.5)
    changed()
  end

  local function mousedown(ev)
    if ev.button ~= nil and MouseButton and ev.button ~= MouseButton.LEFT then return end
    if ev.x >= RX and ev.y >= PH - STRIP_H and ev.y < PH then
      s.scrub = true
      scrubTo(ev.x - RX, RW)
      return
    end
    local r = hitAt(ev.x, ev.y)
    if not r then return end
    if r.kind == "slider" then
      s.drag = r
      dragSlider(r, ev.x)
    elseif r.fn then
      r.fn()
    end
  end

  local function mousemove(ev)
    if s.drag then dragSlider(s.drag, ev.x)
    elseif s.scrub then scrubTo(ev.x - RX, RW) end
  end

  local function mouseup()
    s.drag, s.scrub = nil, false
  end

  local function wheel(ev)
    if ev.x ~= nil and ev.x >= LEFT_W then return end
    local maxScroll = math.max(0, s.contentH - UI_H)
    local d = ((tonumber(ev.deltaY) or 0) > 0) and 30 or -30
    s.scroll = clamp(s.scroll + d, 0, maxScroll)
    repaint()
  end

  dlg = Dialog{ title = "PixRig Import (3D animation)", onclose = closeAll }
  if not dlg then
    app.alert("PixRig Import needs the Aseprite GUI.")
    return nil
  end
  dlg:canvas{ id = "pv", width = UI_W, height = UI_H, onpaint = onpaint,
    onmousedown = guard(mousedown), onmousemove = guard(mousemove), onmouseup = guard(mouseup),
    onwheel = guard(wheel) }
  dlg:show{ wait = false }

  return {
    close = function() if dlg then pcall(function() dlg:close() end) end end,
    state = s,                                   -- exposed for the test harness
    rect = function(id) return s.rects[id] end,
  }
end

return M
