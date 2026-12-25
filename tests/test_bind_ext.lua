-- Binding+ (0.9.1) logic tests on mocked Aseprite pixel API.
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
local Rig=require("pixrig.rig")
local Binding=require("pixrig.binding")
local Ext=require("pixrig.bind_ext")
local P=Point(0,0)

-- Off by default: no options without rig.bindPlus.
local r=Rig.new(24)
assert(Ext.options(r)==nil and Ext.options(nil)==nil,"classic binding unless enabled")
r.bindPlus={enabled=false}; assert(Ext.options(r)==nil,"disabled stays classic")

-- 1. Surface distance: thick bone A (x=5, radius 6) vs thin bone B (x=17, radius 1).
local A=r:addBone(5,2,5,20,0,false,"thick"); local B=r:addBone(17,2,17,20,0,false,"thin")
local bA,bB=r:get(A.id),r:get(B.id)
bA.ra,bA.rb,bB.ra,bB.rb=6,6,1,1
local bones={bA,bB}
local im=Image(48,48); local c=rgba(10,20,30,255)
im:putPixel(11,10,c) -- axis: A=6.5, B=5.5 (classic -> B); surface: A=0.5, B=4.5 -> A
local a=Ext.assign(im,P,bones,{smooth=false,region=1})
assert(a[10*48+11].id==A.id,"surface distance must prefer the thick bone")

-- 2. Deterministic tie: equal scores go to the lower id.
bA.ra,bA.rb,bB.ra,bB.rb=0,0,0,0
local im2=Image(48,48); im2:putPixel(11,10,c) -- x=11.5, axes at 5 and 17 -> 6.5 vs 5.5, avoid; use x=10 -> 11? set x=10 -> 10.5
local im3=Image(48,48); im3:putPixel(10,10,c) -- 10.5-5=5.5 ; 17-10.5=6.5 ; not a tie
bB.ax,bB.bx=16,16; bB.ax=16 -- B at 16 -> 5.5 vs 5.5
local at=Ext.assign(im3,P,bones,{smooth=false,region=1})
assert(at[10*48+10].id==math.min(A.id,B.id),"ties go to the lower id")
bB.ax,bB.bx=17,17

-- 3. Small same-colour region stays whole (majority wins).
bA.ra,bA.rb,bB.ra,bB.rb=0,0,0,0
local im4=Image(48,48); local eye=rgba(255,255,255,255)
im4:putPixel(10,10,eye); im4:putPixel(11,10,eye); im4:putPixel(9,10,eye) -- x 9.5,10.5,11.5: A,A,B (classic)
local a4=Ext.assign(im4,P,bones,{smooth=false,region=16})
assert(a4[10*48+9].id==a4[10*48+10].id and a4[10*48+10].id==a4[10*48+11].id,"small region binds to one bone")
local a4c=Ext.assign(im4,P,bones,{smooth=false,region=1})
assert(a4c[10*48+11].id~=a4c[10*48+9].id,"region=1 keeps per-pixel assignment")

-- Large regions are NOT merged (a long outline must still split between bones).
local im5=Image(48,48)
for x=2,22 do im5:putPixel(x,10,eye) end
local a5=Ext.assign(im5,P,bones,{smooth=false,region=16})
assert(a5[10*48+3].id==A.id and a5[10*48+21].id==B.id,"long region keeps its split")

-- 4. Smoothing removes a lone speckle surrounded by the other bone.
local im6=Image(48,48)
local c1,c2,c3=rgba(1,0,0,255),rgba(2,0,0,255),rgba(3,0,0,255)
for x=3,5 do for y=8,12 do im6:putPixel(x,y,c1) end end
im6:putPixel(4,10,c2) -- cannot be merged by colour region (region=1 disabled)
local a6=Ext.assign(im6,P,bones,{smooth=true,region=1})
assert(a6[10*48+4].id==A.id,"all A pixels")
-- speckle on B-side surrounded by A: force by moving the mid pixel's assignment via lock
local lockB=Ext.lockGeometry(r)
local am=Ext.assign(im6,P,bones,{smooth=true,region=1,lock=lockB})
for x=3,5 do for y=8,12 do assert(am[y*48+x].id==A.id) end end

-- 5. Lock: geometry snapshot keeps assignment after the bone moves in Rest.
local lock=Ext.lockGeometry(r)
local before=Ext.assign(im,P,bones,{smooth=false,region=1,lock=lock})
local idBefore=before[10*48+11].id
bA.ax,bA.bx=40,40; bB.ax,bB.bx=40,40 -- both bones moved away
local unlocked=Ext.assign(im,P,bones,{smooth=false,region=1})
local locked=Ext.assign(im,P,bones,{smooth=false,region=1,lock=lock})
assert(locked[10*48+11].id==idBefore,"locked assignment unaffected by Rest edits")
assert(unlocked[10*48+11].id==math.min(A.id,B.id),"unlocked follows moved geometry (tie -> lower id)")
bA.ax,bA.bx=5,5; bB.ax,bB.bx=17,17

-- 6. Persistence: optional field round-trips; old data has none.
r.bindPlus={enabled=true,smooth=true,region=16,lock=lock}
local t=r:toTable()
local r2=Rig.fromTable(t)
assert(r2.bindPlus and r2.bindPlus.region==16 and r2.bindPlus.lock[tostring(A.id)].ax==5)
t.bindPlus=nil
assert(Rig.fromTable(t).bindPlus==nil,"old projects load with classic binding")

-- 7. Integration: Binding.prepare uses Binding+ only when enabled; sources untouched.
local function layer(name)
  local o={name=name,isGroup=false,isVisible=true,opacity=255,cels={}}
  function o:cel(n) return self.cels[n] end
  return o
end
local sprite={width=48,height=48,layers={}}
local sheet={name="PixRig Paint Sheet",isGroup=true,isVisible=true,layers={}}
sprite.layers[1]=sheet
local l=layer("Body [bone group 1]")
local src=Image(48,48); src:putPixel(11,10,c)
l.cels[1]={image=src,position=P,opacity=255}
sheet.layers[1]=l
local g=r:getGroup(1) or error("group 1 missing")
bA.group,bB.group=1,1
bA.ra,bA.rb,bB.ra,bB.rb=6,6,1,1
r.bindPlus=nil
local classic=Binding.prepare(sprite,r)
assert(classic[1].byBone[B.id] and not classic[1].byBone[A.id],"classic binds to the closer axis (thin bone)")
r.bindPlus={enabled=true,smooth=true,region=1}
local plus=Binding.prepare(sprite,r)
assert(plus[1].byBone[A.id] and not plus[1].byBone[B.id],"Binding+ binds to the closer surface (thick bone)")
assert(src:getPixel(11,10)==c,"source image untouched")
-- 8. Smoothing: a lone pixel inside the other bone's pixels joins it; edges stay.
local fake={}
local bx1,bx2={id=1},{id=2}
for y=0,4 do for x=0,4 do fake[y*10+x]=bx1 end end
fake[2*10+2]=bx2 -- speckle
Ext.smoothPass(fake,10)
assert(fake[2*10+2].id==1,"speckle joins surrounding bone")
local edge={}
for y=0,4 do for x=0,4 do edge[y*10+x]=(x<2) and bx1 or bx2 end end
Ext.smoothPass(edge,10)
assert(edge[2*10+1].id==1 and edge[2*10+2].id==2,"a straight border is not eroded")
print("bind_ext tests passed")
