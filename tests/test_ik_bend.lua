-- Keyed IK bend side (0.9.3).
package.path = "./?.lua;" .. package.path
local Rig = require("pixrig.rig")
local json = require("pixrig.json")
local function posedBy(posed, id) for _, b in ipairs(posed) do if b.id == id then return b end end end

local r = Rig.new(32)
local hip = r:addBone(16, 8, 16, 10, 0, false, "hip")
local thigh = r:addBone(16, 10, 16, 16, hip.id, true, "thigh")
local shin = r:addBone(16, 16, 16, 22, thigh.id, true, "shin")
local anim = r:currentAnim()
local ik, ctl = r:addController(shin.id, 2, 1)
r:setKey(anim, ctl.id, 1, nil, 4, -3) -- foot reached to the side, same target all frames
for f = 2, 8 do r:setKey(anim, ctl.id, f, nil, 4, -3) end
local function kneeX(f) return posedBy(r:pose(anim, f), thigh.id).bx end
local k1 = kneeX(1)

-- without bend keys every frame bends the same way (old behaviour)
for f = 2, 8 do assert(math.abs(kneeX(f) - k1) < 1e-6, "static bend identical on all frames") end
assert(r:ikBendAt(anim, ik, 5) == 1 and r:ikBendAt(nil, ik, 5) == 1)

-- key at frame 4: frames 1-3 unchanged, 4-8 flipped
r:setIKBendKey(anim, ik, 4, -1)
for f = 1, 3 do assert(math.abs(kneeX(f) - k1) < 1e-6, "frames before the key keep the old bend") end
for f = 4, 8 do
  assert(r:ikBendAt(anim, ik, f) == -1)
  assert(math.abs(kneeX(f) - k1) > 0.5, "frames from the key are flipped")
end
-- a second key at 7 flips back
r:setIKBendKey(anim, ik, 7, 1)
assert(math.abs(kneeX(6) - k1) > 0.5 and math.abs(kneeX(7) - k1) < 1e-6 and math.abs(kneeX(8) - k1) < 1e-6)
-- Rest / Assembly (no anim) use the static bend
assert(r:ikBendAt(nil, ik, 4) == 1)

-- save / load keeps keys; old data has none
local r2 = Rig.fromTable(json.decode(json.encode(r:toTable())))
local a2 = r2:currentAnim()
assert(r2:ikBendAt(a2, r2.iks[1], 5) == -1 and r2:ikBendAt(a2, r2.iks[1], 8) == 1, "keys survive JSON round trip")
local t = r:toTable(); t.anims[1].ikKeys = nil
assert(Rig.fromTable(t):currentAnim().ikKeys == nil, "old animations have no bend keys")

-- clearing keys restores the static bend
assert(r:clearIKBendKey(anim, ik, 4) and r:clearIKBendKey(anim, ik, 7))
assert(anim.ikKeys == nil and math.abs(kneeX(5) - k1) < 1e-6)
print("ik bend key tests passed")
