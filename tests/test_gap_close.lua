-- Gap closing (0.9.4): heal rotation holes + bridge parent/child joints.
package.path="./?.lua;"..package.path
ColorMode={RGB=1}
Point=function(x,y) return {x=x,y=y} end
local function rgba(r,g,b,a) return r | (g<<8) | (b<<16) | ((a or 255)<<24) end
local pc={rgba=rgba,rgbaR=function(c) return c&255 end,rgbaG=function(c) return (c>>8)&255 end,
  rgbaB=function(c) return (c>>16)&255 end,rgbaA=function(c) return (c>>24)&255 end}
app={pixelColor=pc,refresh=function() end,transaction=function(_,fn) return fn() end}
Image=function(w,h)
  local px={}; local im={width=w,height=h}
  function im:putPixel(x,y,c) px[y*w+x]=c end
  function im:getPixel(x,y) return px[y*w+x] or 0 end
  return im
end
local Ext=require("pixrig.bind_ext")
local Binding=require("pixrig.binding")
local Rig=require("pixrig.rig")
local W,H=24,24
local red,blue=rgba(200,0,0,255),rgba(0,0,200,255)

local function scene(cells)
  local im,own=Image(W,H),{}
  for _,c in ipairs(cells) do im:putPixel(c[1],c[2],c[3]); own[c[2]*W+c[1]]=c[4] end
  return im,own
end
local function filled(own,x,y) return own[y*W+x]~=nil end

-- 1. Hole inside one bone's piece is healed with the surrounding colour.
do
  local cells={}
  for y=5,9 do for x=5,9 do if not (x==7 and y==7) then cells[#cells+1]={x,y,red,1} end end end
  local im,own=scene(cells)
  local n=Ext.closeGaps(im,own,W,H,{heal=true,bridge=0,linked={}})
  assert(n==1 and filled(own,7,7) and im:getPixel(7,7)==red,"single-pixel hole healed")
end

-- 2. A 1 px line gap between two UNRELATED bones is kept (arm beside torso).
do
  local cells={}
  for y=5,9 do cells[#cells+1]={5,y,red,1}; cells[#cells+1]={7,y,blue,2} end
  local im,own=scene(cells)
  Ext.closeGaps(im,own,W,H,{heal=true,bridge=2,linked={}})
  for y=5,9 do assert(not filled(own,6,y),"unrelated bones must not be fused") end
end

-- 3. Same gap between PARENT/CHILD bones is bridged from the nearer side.
do
  local cells={}
  for y=5,9 do cells[#cells+1]={5,y,red,1}; cells[#cells+1]={8,y,blue,2} end -- gap x=6,7
  local im,own=scene(cells)
  local linked={[1]={[2]=true},[2]={[1]=true}}
  Ext.closeGaps(im,own,W,H,{heal=true,bridge=2,linked=linked})
  for y=5,9 do
    assert(filled(own,6,y) and im:getPixel(6,y)==red,"left half takes parent colour")
    assert(filled(own,7,y) and im:getPixel(7,y)==blue,"right half takes child colour")
  end
end

-- 4. Gap wider than `bridge` stays open; bridge=0 disables bridging.
do
  local cells={}
  for y=5,9 do cells[#cells+1]={5,y,red,1}; cells[#cells+1]={10,y,blue,2} end -- 4 px gap
  local linked={[1]={[2]=true},[2]={[1]=true}}
  local im,own=scene(cells)
  Ext.closeGaps(im,own,W,H,{heal=false,bridge=2,linked=linked})
  assert(not filled(own,7,7) and not filled(own,8,7),"wide gap not bridged")
  local im2,own2=scene({{5,5,red,1},{8,5,blue,2}})
  Ext.closeGaps(im2,own2,W,H,{heal=false,bridge=0,linked=linked})
  assert(not filled(own2,6,5),"bridge=0 is off")
end

-- 5. Nothing is added outside: a lone piece does not grow.
do
  local cells={}
  for y=5,9 do for x=5,9 do cells[#cells+1]={x,y,red,1} end end
  local im,own=scene(cells)
  local before=0; for _ in pairs(own) do before=before+1 end
  Ext.closeGaps(im,own,W,H,{heal=true,bridge=3,linked={}})
  local after=0; for _ in pairs(own) do after=after+1 end
  assert(before==after,"solid piece unchanged")
end

-- 6. Options plumbing: Binding+ off => no post pass; on => defaults.
assert(Ext.postOptions(nil,{})==nil)
local po=Ext.postOptions({enabled=true},{})
assert(po.heal==true and po.bridge==2)
assert(Ext.postOptions({heal=false,bridge=0},{})==nil)
assert(Ext.postOptions({bridge=99},{}).bridge==6,"bridge clamped")

-- 7. Integration: two linked bones, child bent, render closes the joint wedge.
do
  local r=Rig.new(W)
  local A=r:addBone(4,12,12,12,0,false,"upper")
  local B=r:addBone(12,12,20,12,0,false,"lower")
  local a,b=r:get(A.id),r:get(B.id)
  a.group,b.group=1,1; b.parent=a.id
  local function layer(name)
    local o={name=name,isGroup=false,isVisible=true,opacity=255,cels={}}
    function o:cel(n) return self.cels[n] end
    return o
  end
  local src=Image(W,H)
  for y=9,14 do for x=4,19 do src:putPixel(x,y,(x<12) and red or blue) end end
  local sprite={width=W,height=H,layers={}}
  local sheet={name="PixRig Paint Sheet",isGroup=true,isVisible=true,layers={}}
  local l=layer("Limb [bone group 1]"); l.cels[1]={image=src,position=Point(0,0),opacity=255}
  sheet.layers[1]=l; sprite.layers[1]=sheet
  local function render(plus)
    r.bindPlus=plus
    local prep=Binding.prepare(sprite,r)
    local ang=math.rad(50)
    local T={
      [A.id]={c=1,s=0,tx=0,ty=0},
      [B.id]={c=math.cos(ang),s=math.sin(ang),tx=12-12*math.cos(ang)+12*math.sin(ang),ty=12-12*math.sin(ang)-12*math.cos(ang)},
    }
    return Binding.render(prep,T,W,H)[1],prep
  end
  local function count(im) local n=0 for y=0,H-1 do for x=0,W-1 do if pc.rgbaA(im:getPixel(x,y))>0 then n=n+1 end end end return n end
  local plain=render({enabled=true,smooth=false,region=1,heal=false,bridge=0})
  local closed,prep=render({enabled=true,smooth=false,region=1})
  assert(prep[1].post and prep[1].post.linked[A.id][B.id],"linked parent/child recorded")
  assert(count(closed)>=count(plain),"gap fill never removes pixels")
  print("joint demo: pixels plain="..count(plain).." closed="..count(closed))
  assert(count(closed)>count(plain),"wedge at the bend is filled")
  local off=render(nil)
  assert(count(off)==count(plain),"Binding+ off: identical to 0.9.0 render")
  assert(src:getPixel(11,10)==red,"source untouched")
end
print("gap close tests passed")
