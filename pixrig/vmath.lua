-- Small 3D math helpers for the GLB import (PB-070). Pure Lua, no Aseprite API.
--
-- Quaternions are { x, y, z, w } (glTF order). 4x4 matrices are flat arrays of
-- 16 numbers in COLUMN-MAJOR order (glTF order): element (row r, column c),
-- both 0-based, lives at m[c * 4 + r + 1]; translation is m[13], m[14], m[15].

local V = {}

local sqrt, sin, cos, acos = math.sqrt, math.sin, math.cos, math.acos

function V.quatNormalize(q)
  local x, y, z, w = q[1], q[2], q[3], q[4]
  local l = sqrt(x * x + y * y + z * z + w * w)
  if l < 1e-12 then return { 0, 0, 0, 1 } end
  return { x / l, y / l, z / l, w / l }
end

-- Spherical interpolation along the shortest arc; result is normalised.
function V.quatSlerp(a, b, t)
  local ax, ay, az, aw = a[1], a[2], a[3], a[4]
  local bx, by, bz, bw = b[1], b[2], b[3], b[4]
  local d = ax * bx + ay * by + az * bz + aw * bw
  if d < 0 then
    d = -d
    bx, by, bz, bw = -bx, -by, -bz, -bw
  end
  local k0, k1
  if d > 0.9995 then
    k0, k1 = 1 - t, t                       -- nearly equal: normalised lerp
  else
    if d > 1 then d = 1 end
    local th = acos(d)
    local s = sin(th)
    k0, k1 = sin((1 - t) * th) / s, sin(t * th) / s
  end
  return V.quatNormalize({ ax * k0 + bx * k1, ay * k0 + by * k1, az * k0 + bz * k1, aw * k0 + bw * k1 })
end

function V.mat4Identity()
  return { 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 }
end

-- a * b (apply b first, then a)
function V.mat4Mul(a, b)
  local o = {}
  for c = 0, 3 do
    local b1, b2, b3, b4 = b[c * 4 + 1], b[c * 4 + 2], b[c * 4 + 3], b[c * 4 + 4]
    for r = 1, 4 do
      o[c * 4 + r] = a[r] * b1 + a[4 + r] * b2 + a[8 + r] * b3 + a[12 + r] * b4
    end
  end
  return o
end

-- M = T * R * S
function V.mat4FromTRS(t, q, s)
  local x, y, z, w = q[1], q[2], q[3], q[4]
  local r00, r01, r02 = 1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)
  local r10, r11, r12 = 2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)
  local r20, r21, r22 = 2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)
  local sx, sy, sz = s[1], s[2], s[3]
  return {
    r00 * sx, r10 * sx, r20 * sx, 0,
    r01 * sy, r11 * sy, r21 * sy, 0,
    r02 * sz, r12 * sz, r22 * sz, 0,
    t[1], t[2], t[3], 1,
  }
end

-- Splits a matrix into translation, rotation (quaternion) and scale.
-- Shear is ignored; a negative determinant is folded into the X scale.
function V.mat4Decompose(m)
  local sx = sqrt(m[1] * m[1] + m[2] * m[2] + m[3] * m[3])
  local sy = sqrt(m[5] * m[5] + m[6] * m[6] + m[7] * m[7])
  local sz = sqrt(m[9] * m[9] + m[10] * m[10] + m[11] * m[11])
  local det = m[1] * (m[6] * m[11] - m[10] * m[7])
    - m[5] * (m[2] * m[11] - m[10] * m[3])
    + m[9] * (m[2] * m[7] - m[6] * m[3])
  if det < 0 then sx = -sx end
  local ix = (sx ~= 0) and 1 / sx or 1
  local iy = (sy ~= 0) and 1 / sy or 1
  local iz = (sz ~= 0) and 1 / sz or 1
  local r00, r10, r20 = m[1] * ix, m[2] * ix, m[3] * ix
  local r01, r11, r21 = m[5] * iy, m[6] * iy, m[7] * iy
  local r02, r12, r22 = m[9] * iz, m[10] * iz, m[11] * iz
  local x, y, z, w
  local tr = r00 + r11 + r22
  if tr > 0 then
    local s = sqrt(tr + 1) * 2
    w = s / 4; x = (r21 - r12) / s; y = (r02 - r20) / s; z = (r10 - r01) / s
  elseif r00 > r11 and r00 > r22 then
    local s = sqrt(1 + r00 - r11 - r22) * 2
    w = (r21 - r12) / s; x = s / 4; y = (r01 + r10) / s; z = (r02 + r20) / s
  elseif r11 > r22 then
    local s = sqrt(1 + r11 - r00 - r22) * 2
    w = (r02 - r20) / s; x = (r01 + r10) / s; y = s / 4; z = (r12 + r21) / s
  else
    local s = sqrt(1 + r22 - r00 - r11) * 2
    w = (r10 - r01) / s; x = (r02 + r20) / s; y = (r12 + r21) / s; z = s / 4
  end
  return { m[13], m[14], m[15] }, V.quatNormalize({ x, y, z, w }), { sx, sy, sz }
end

-- Transform a point (w = 1).
function V.mat4Point(m, x, y, z)
  return m[1] * x + m[5] * y + m[9] * z + m[13],
         m[2] * x + m[6] * y + m[10] * z + m[14],
         m[3] * x + m[7] * y + m[11] * z + m[15]
end

return V
