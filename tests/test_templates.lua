package.path="./?.lua;"..package.path
local Rig=require("pixrig.rig")
local T=require("pixrig.templates")
local rig=Rig.new(32)
rig.mirror.enabled=true
local ok,n=T.humanoid(rig,64,64)
assert(ok and n==16,"expected 16 humanoid bones")
assert(rig:get(1).name=="hips")
assert(rig:currentAnim().frames==8,"animation schema changed")
assert(rig:get(5).mirrorOf>0,"left and right arms not paired")
assert(T.humanoid(rig,64,64)==false,"template overwrote existing skeleton")
local restored=Rig.fromTable(rig:toTable())
assert(#restored.bones==16,"serialization broke")
assert(restored:get(5).mirrorOf>0,"mirroring lost during serialization")

-- v0.9.6: bones are spread over skin groups, mirrored pairs share a group
local expect = {
  hips="Torso", chest="Torso", neck="Head", head="Head",
  upper_arm_L="Arm L", forearm_L="Arm L", hand_L="Arm L",
  upper_arm_R="Arm R", forearm_R="Arm R", hand_R="Arm R",
  thigh_L="Leg L", shin_L="Leg L", foot_L="Leg L",
  thigh_R="Leg R", shin_R="Leg R", foot_R="Leg R",
}
local count = 0
for _, b in ipairs(rig.bones) do
  local g = rig:getGroup(b.group)
  assert(g, "bone "..b.name.." has no group")
  assert(g.name == expect[b.name], b.name.." is in group "..g.name.." (expected "..tostring(expect[b.name])..")")
  count = count + 1
end
assert(count == 16)
for _, b in ipairs(rig.bones) do
  local t = rig:twin(b)
  if t then
    local s = b.name:gsub("_L$", "_R")
    assert(rig:getGroup(t.group).name:gsub(" [LR]$", "") == rig:getGroup(b.group).name:gsub(" [LR]$", ""), "mirror pair in different body parts")
  end
end
assert(#rig.groups == 6, "expected 6 groups, got "..#rig.groups)
assert(rig:groupByName("Body") == nil, "default group should be reused as Torso")
assert(rig.groups[1].name == "Torso" and rig.groups[6].name == "Head", "group order changed")
local gr = Rig.fromTable(rig:toTable())
assert(#gr.groups == 6 and gr:get(1).group == gr.groups[1].id, "groups lost in serialization")

-- a rig with its own groups keeps them; template groups are added by name
local r2 = Rig.new(32)
r2:addGroup("Custom")
assert(T.humanoid(r2, 64, 64))
assert(r2:groupByName("Body") and r2:groupByName("Custom") and r2:groupByName("Torso"))
assert(r2:groupByName("Head"), "Head missing in rig with custom groups")
print("template tests passed")
