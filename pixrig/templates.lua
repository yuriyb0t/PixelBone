-- PixelBone v0.7 UI helper: add a small humanoid rest rig using the EXISTING
-- Rig:addBone API. No new animation or persistence format is introduced.
-- v0.9.6: bones are spread over skin groups (Torso, Legs, Arms, Head) instead
-- of all landing in the single default group, so Auto Bone Binding and layer
-- order can tell the body parts apart.
local T = {}

-- Bottom -> top order of the skin groups (export draws groups in list order).
T.GROUPS = { "Torso", "Leg R", "Leg L", "Arm R", "Arm L", "Head" }

-- Finds a group by name or creates it. A pristine default group "Body"
-- (only that one, still unrenamed) is reused as "Torso" so no empty group stays.
local function ensureGroups(rig)
  local ids = {}
  if #rig.groups == 1 and rig.groups[1].name == "Body" then
    rig:renameGroup(rig.groups[1].id, T.GROUPS[1])
  end
  for _, name in ipairs(T.GROUPS) do
    local g = rig:groupByName(name) or rig:addGroup(name)
    ids[name] = g.id
  end
  return ids
end

function T.humanoid(rig, width, height)
  if #rig.bones ~= 0 then
    return false, "Humanoid template requires an empty skeleton (existing bones are untouched)."
  end
  if width < 16 or height < 16 then
    return false, "Make the sprite at least 16 x 16 pixels for this template."
  end
  local scale = math.min(width, height) / 64
  local cx, cy = width / 2, height * 0.52
  local function pt(dx,dy)
    return math.floor(cx+dx*scale)+0.5, math.floor(cy+dy*scale)+0.5
  end
  local gids = ensureGroups(rig)
  local prevActive = rig.activeGroup
  local function bone(name, x1,y1,x2,y2,parent,connected,group)
    local ax,ay=pt(x1,y1)
    local bx,by=pt(x2,y2)
    rig.activeGroup = gids[group]
    return rig:addBone(ax,ay,bx,by,parent and parent.id or 0,connected,name)
  end

  -- Suppress automatic mirroring while adding explicit _L/_R names.
  local mirroring = rig.mirror.enabled
  rig.mirror.enabled = false
  local hips=bone("hips",0,1,0,-5,nil,false,"Torso")
  local chest=bone("chest",0,-5,0,-17,hips,true,"Torso")
  local neck=bone("neck",0,-17,0,-20,chest,true,"Head")
  bone("head",0,-20,0,-26,neck,true,"Head")
  for _,side in ipairs({ {"L",-1},{"R",1} }) do
    local s=side[2]
    local arm,leg="Arm "..side[1],"Leg "..side[1]
    local upper=bone("upper_arm_"..side[1],2*s,-16,9*s,-12,chest,false,arm)
    local lower=bone("forearm_"..side[1],9*s,-12,15*s,-8,upper,true,arm)
    bone("hand_"..side[1],15*s,-8,17*s,-7,lower,true,arm)
    local thigh=bone("thigh_"..side[1],3*s,1,5*s,13,hips,false,leg)
    local shin=bone("shin_"..side[1],5*s,13,6*s,23,thigh,true,leg)
    bone("foot_"..side[1],6*s,23,10*s,24,shin,true,leg)
  end
  rig.activeGroup = rig:getGroup(prevActive) and prevActive or gids["Torso"]
  rig.mirror.axisX = width/2
  rig.mirror.enabled = mirroring
  rig:symmetrize()
  rig:touch()
  return true, #rig.bones
end

return T
