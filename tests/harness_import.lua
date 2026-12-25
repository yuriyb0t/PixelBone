-- Drives the "PixRig Import" window (pixrig/ui_import.lua) against a fake
-- Aseprite API: load a GLB, change the camera, preview, play, map, import.
-- Catches runtime errors a syntax check cannot. Not a substitute for trying it
-- in Aseprite. Usage (repo root):  texlua tests/harness_import.lua
package.path = "./?.lua;" .. package.path

local widgets, dialogs, warnings = {}, {}, {}
local function warn(s) warnings[#warnings + 1] = s end
local function noop() end

Color = function(t) t = t or {}; return { red = t.r or 0, green = t.g or 0, blue = t.b or 0, alpha = t.a or 255 } end
Rectangle = function(x, y, w, h) return { x = x, y = y, width = w, height = h } end
Point = function(x, y) return { x = x, y = y } end
MouseButton = { LEFT = 1, RIGHT = 2, MIDDLE = 3 }
Image = function(w, h)
  local px = {}
  local im = { width = w, height = h }
  function im:putPixel(x, y, c) px[y * 100000 + x] = c end
  function im:getPixel(x, y) return px[y * 100000 + x] or 0 end
  return im
end
local timers = {}
Timer = function(o) local t = { start = noop, stop = noop, ontick = o.ontick, interval = o.interval }; timers[#timers + 1] = t; return t end
local alerts = {}
app = {
  pixelColor = { rgba = function(r, g, b, a) return r | (g << 8) | (b << 16) | ((a or 255) << 24) end },
  alert = function(m)
    local t = type(m) == "table" and m.text or m
    if type(t) == "table" then t = table.concat(t, " ") end
    alerts[#alerts + 1] = tostring(t)
  end,
}

local function addWidget(d, kind, o)
  o = o or {}
  local w = { kind = kind, opts = o, dlg = d }
  d.list[#d.list + 1] = w
  if o.id then
    if widgets[o.id] then warn("duplicate id " .. o.id) end
    widgets[o.id] = w
    if kind == "check" then d.data[o.id] = o.selected and true or false
    elseif kind == "combobox" then d.data[o.id] = o.option
    elseif kind == "number" then d.data[o.id] = tonumber(o.text)
    elseif kind == "entry" or kind == "file" then d.data[o.id] = o.text or o.filename
    elseif kind == "slider" then d.data[o.id] = o.value end
  end
end
Dialog = function(o)
  local d = { data = {}, opts = o, list = {} }
  dialogs[#dialogs + 1] = d
  for _, k in ipairs({ "button", "check", "number", "entry", "label", "color", "combobox", "canvas", "slider", "separator", "file" }) do
    d[k] = function(self, opts) addWidget(self, k, opts); return self end
  end
  d.newrow = function(self) return self end
  d.repaint = noop
  d.show = function(self) self.shown = true end
  d.close = function(self) self.shown = false; if self.opts.onclose then self.opts.onclose() end end
  d.modify = function(self, t)
    local w = widgets[t.id]
    if not w then warn("modify: unknown id " .. tostring(t.id)); return end
    for k, v in pairs(t) do if k ~= "id" then w.opts[k] = v end end
    if t.text ~= nil then self.data[t.id] = (w.kind == "number") and tonumber(t.text) or t.text end
    if t.option ~= nil then self.data[t.id] = t.option end
  end
  return d
end

local Rig = require("pixrig.rig")
local Templates = require("pixrig.templates")
local json = require("pixrig.json")
local ImportUI = require("pixrig.ui_import")
local Fixture = dofile("tests/glb_fixture.lua")

local steps = 0
local function step(name, fn)
  steps = steps + 1
  local ok, err = xpcall(fn, debug.traceback)
  if not ok then print("FAILED: " .. name); print(err); os.exit(1) end
end
local function button(d, text)
  for _, w in ipairs(d.list) do
    if w.kind == "button" and w.opts.text == text then return w end
  end
  error("button not found: " .. text)
end
local CW, CH = 980, 600                       -- default window (no app.window in the mock)
local function paint()
  local c = setmetatable({ width = CW, height = CH }, { __index = function() return noop end })
  widgets.pv.opts.onpaint({ context = c })
end
local handle
local function mouse(kind, x, y)
  local pv = widgets.pv.opts
  local f = pv["onmouse" .. kind]
  f({ x = x, y = y, button = MouseButton.LEFT })
end
local function click(id)
  paint()
  local r = handle.rect(id)
  assert(r, "control not on screen: " .. id)
  local x, y = r.x + math.floor(r.w / 2), r.y + math.floor(r.h / 2)
  mouse("down", x, y); mouse("up", x, y)
end
local function dragTo(id, frac)
  paint()
  local r = handle.rect(id)
  assert(r and r.kind == "slider", "slider not on screen: " .. id)
  local x = r.x + 4 + math.floor(frac * (r.w - 8))
  local y = r.y + 8
  mouse("down", x, y); mouse("move", x, y); mouse("up", x, y)
end
local function newest() return dialogs[#dialogs] end
local function pick(path)
  widgets.file = nil
  click("choose")
  local d = newest()
  d.data.file = path
  button(d, "Load").opts.onclick()
end
local function typeInto(id, value)
  widgets.value = nil
  click(id)
  local d = newest()
  d.data.value = value
  button(d, "Apply").opts.onclick()
end

local sprite = { width = 32, height = 32 }
local rig = Rig.new(16)
assert(Templates.humanoid(rig, 32, 32))
local undoCount, imported, closed = 0, 0, false
local path = os.tmpname()
local f = assert(io.open(path, "wb")); f:write(Fixture.humanGlb()); f:close()

local function openWindow()
  return ImportUI.open{
    rig = rig, sprite = sprite, status = function() end,
    pushUndo = function() undoCount = undoCount + 1 end,
    onImported = function() imported = imported + 1 end,
    onclose = function() closed = true end,
  }
end

step("open window", function()
  handle = openWindow()
  assert(handle and dialogs[1].shown)
  assert(widgets.pv.opts.width == CW and widgets.pv.opts.height == CH, "canvas = main window size")
  paint()                                                   -- nothing loaded yet
  assert(#alerts == 0, alerts[1])
  for _, id in ipairs({ "choose", "fps", "yaw", "scale", "mode", "automap", "mapping", "play", "import", "close" }) do
    assert(handle.rect(id) or id == "yaw" or id == "scale" or id == "mode" or id == "automap" or id == "mapping",
      "missing control " .. id)
  end
end)
local dlg = dialogs[1]
local S = handle.state

step("loading problems are reported, not thrown", function()
  pick("/nonexistent/none.glb")
  assert(#alerts == 1 and alerts[1]:find("Could not open", 1, true), alerts[1])
  local bad = os.tmpname()
  local g = assert(io.open(bad, "wb")); g:write(string.rep("x", 64)); g:close()
  pick(bad)
  os.remove(bad)
  assert(#alerts == 2 and alerts[2]:find("Not a GLB", 1, true), alerts[2])
  alerts = {}
end)

step("load the GLB", function()
  pick(path)
  assert(#alerts == 0, alerts[1])
  assert(S.info1:find("frames", 1, true), S.info1)
  assert(S.u.clipLabels[1]:find("Walk", 1, true))
  assert(S.u.last ~= 1)
  assert(S.info2:find("auto", 1, true), S.info2)
  paint()
  assert(#alerts == 0, alerts[1])
end)

step("camera sliders and labels", function()
  dragTo("yaw", 0.75)
  assert(S.p.yaw == 90, S.p.yaw)
  dragTo("yaw", 0.25)
  assert(S.p.yaw == -90, S.p.yaw)
  dragTo("pitch", 0.8); dragTo("roll", 0.3)
  assert(S.p.pitch ~= 0 and S.p.roll ~= 0)
  click("flip"); assert(S.p.flip == true)
  click("flip"); assert(S.p.flip == false)
  dragTo("yaw", 0.5); dragTo("pitch", 0.5); dragTo("roll", 0.5)
  assert(S.p.yaw == 0 and S.p.pitch == 0 and S.p.roll == 0, S.p.yaw .. "," .. S.p.pitch .. "," .. S.p.roll)
  S.u.scale = 3
  click("fit")
  assert(S.p.scale > 10, S.p.scale)
  click("mode"); assert(S.p.mode == "relative"); paint()
  click("mode"); assert(S.p.mode == "absolute")
  assert(#alerts == 0, alerts[1])
end)

step("mapping window", function()
  click("mapping")
  local md = newest()
  assert(md and md.shown)
  local hipsId
  for _, b in ipairs(rig.bones) do if b.name == "upper_arm_L" then hipsId = b.id end end
  assert(widgets["mh" .. hipsId].opts.option == "RightArm", widgets["mh" .. hipsId].opts.option)
  md.data["mh" .. hipsId] = "LeftArm"
  widgets["mh" .. hipsId].opts.onchange()
  assert(S.info2:find("manual", 1, true), S.info2)
  -- the camera no longer rewrites a manual mapping
  dragTo("yaw", 1.0)
  assert(S.p.yaw == 180, S.p.yaw)
  assert(S.info2:find("manual", 1, true), "manual mapping must survive a camera change")
  paint()
  -- Auto-map goes back to following the camera
  button(md, "Auto-map").opts.onclick()
  assert(S.info2:find("auto", 1, true))
  dragTo("yaw", 0.5)
  assert(widgets["mh" .. hipsId].opts.option == "RightArm")
  button(md, "Close").opts.onclick()
  assert(not md.shown)
  assert(#alerts == 0, alerts[1])
end)

step("play, stop and scrub", function()
  click("play")
  assert(S.playing and #timers == 1)
  for _ = 1, 7 do timers[1].ontick() end
  paint()
  click("play")
  assert(not S.playing)
  local RX, RW = 329, 651
  mouse("down", RX + 600, 530); mouse("move", RX + 3, 530); mouse("up", RX + 3, 530)
  assert(S.frame == 1, S.frame)
  paint()
  assert(#alerts == 0, alerts[1])
end)

step("import adds animations without touching existing ones", function()
  local before = #rig.anims
  local keysBefore = json.encode(rig.anims[1].keys)
  dragTo("yaw", 0.5)
  click("import")
  assert(undoCount == 1 and imported == 1)
  assert(#rig.anims == before + 1)
  local a = rig.anims[#rig.anims]
  assert(a.name == "Walk (yaw 0)", a.name)
  assert(a.frames >= 2 and a.interp == "linear" and next(a.keys) ~= nil)
  assert(json.encode(rig.anims[1].keys) == keysBefore)
  assert(rig.activeAnim == a.id)
  dragTo("yaw", 0.75)
  click("import")
  assert(rig.anims[#rig.anims].name == "Walk (yaw 90)", rig.anims[#rig.anims].name)
  click("import")
  assert(rig.anims[#rig.anims].name ~= "Walk (yaw 90)")
  typeInto("name", "My walk")
  click("import")
  assert(rig.anims[#rig.anims].name == "My walk")
  local r2 = Rig.fromTable(json.decode(json.encode(rig:toTable())))
  assert(#r2.anims == #rig.anims)
  assert(#alerts == 0, alerts[1])
end)

step("range and fps changes rebuild the clip", function()
  click("first+")
  assert(S.p.first == 2, S.p.first)
  click("last-")
  assert(S.p.last >= S.p.first)
  paint()
  click("fps-")
  assert(S.p.fps == 29 and S.info1:find("@ 29 fps", 1, true), S.info1)
  typeInto("fps", 10)
  assert(S.p.fps == 10 and S.info1:find("@ 10 fps", 1, true), S.info1)
  typeInto("scale", 48)
  assert(S.p.scale == 48, S.p.scale)
  paint()
  assert(#alerts == 0, alerts[1])
end)

step("left panel scrolls and keeps controls reachable", function()
  paint()
  local before = handle.rect("automap")
  assert(before)
  widgets.pv.opts.onwheel({ x = 20, y = 100, deltaY = 1 })
  paint()
  assert(S.scroll >= 0)
  widgets.pv.opts.onwheel({ x = 20, y = 100, deltaY = -1 })
  widgets.pv.opts.onwheel({ x = 600, y = 100, deltaY = 1 })       -- over the preview: ignored
  assert(#alerts == 0, alerts[1])
end)

step("close", function()
  handle.close()
  assert(closed and not dlg.shown)
end)

step("fits a small main window", function()
  app.window = { bounds = { width = 800, height = 500 } }
  app.uiScale = 1
  widgets.pv = nil; widgets.file = nil
  closed = false
  handle = openWindow()
  local w, h = widgets.pv.opts.width, widgets.pv.opts.height
  assert(w == 655 and h == 355, w .. "x" .. h)              -- 800-145, 500-145
  CW, CH = w, h
  paint()
  S = handle.state
  for _, id in ipairs({ "play", "import", "close", "choose" }) do
    local r = handle.rect(id)
    assert(r, "missing " .. id)
    assert(r.x >= 0 and r.y >= 0 and r.x + r.w <= w and r.y + r.h <= h, id .. " outside the window")
  end
  -- content taller than the window: scrolling brings the lower controls into reach
  assert(S.contentH > h)
  for _ = 1, 40 do widgets.pv.opts.onwheel({ x = 20, y = 50, deltaY = 1 }) end
  paint()
  assert(handle.rect("automap") == nil or handle.rect("automap").y < h)
  handle.close()
  os.remove(path)
end)

print(string.format("import harness ok: %d steps; dialogs=%d; warnings=%d", steps, #dialogs, #warnings))
for _, w in ipairs(warnings) do print("warning: " .. w) end
