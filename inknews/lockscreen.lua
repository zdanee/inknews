-- Ink News lock screen: a large clock with the date (and the weather) on the top half, a news
-- snippet on the bottom half. lock.json is written by the app (snippets, clock style, weather place);
-- weather.json holds the last forecast, fetched by the app and, every half hour (manifest
-- net_interval_sec), by this lock screen itself from Open-Meteo. A new snippet every `every` minutes.

local W, H = 480, 800
local MID = 400

local function font(n) local ok, f = pcall(function() return ctx.fonts[n] end); return ok and f or nil end
local function mw(f, s, bold)
  local ok, w = pcall(function() return f:measure(s, bold and { bold = true } or nil) end)
  return (ok and type(w) == 'number') and w or #s * 11
end
local function read(name)
  local ok, s = pcall(function() return ctx.storage:read(name) end)
  return (ok and type(s) == 'string') and s or nil
end
local function jload(name)
  local raw = read(name)
  if not raw then return nil end
  local ok, v = pcall(function() return ctx.json:decode(raw) end)
  return (ok and type(v) == 'table') and v or nil
end
local function clock()
  local ok, t = pcall(function() return ctx.clock:now() end)
  return (ok and type(t) == 'table') and t or {}
end

local function ellipsize(f, s, maxw, bold)
  if mw(f, s, bold) <= maxw then return s end
  local t = s
  while #t > 0 and mw(f, t .. '\226\128\166', bold) > maxw do t = t:gsub('[%z\1-\127\192-\255][\128-\191]*$', '') end
  return (t:gsub('%s+$', '')) .. '\226\128\166'
end

local function wrap(s, f, maxw, bold, maxlines)
  local out, line = {}, ''
  for word in tostring(s or ''):gmatch('[^%s]+') do
    local cand = line == '' and word or (line .. ' ' .. word)
    if mw(f, cand, bold) <= maxw or line == '' then
      line = cand
    else
      out[#out + 1] = line
      line = word
      if #out >= maxlines then
        out[#out] = ellipsize(f, out[#out] .. ' \226\128\166', maxw, bold)
        return out
      end
    end
  end
  if line ~= '' then
    if #out >= maxlines then out[#out] = ellipsize(f, out[#out] .. ' \226\128\166', maxw, bold)
    else out[#out + 1] = ellipsize(f, line, maxw, bold) end
  end
  return out
end

------------------------------------------------------------------ clock digits

-- seven segments: a top, b top right, c bottom right, d bottom, e bottom left, f top left, g middle
local SEG = { ['0'] = 'abcdef', ['1'] = 'bc', ['2'] = 'abdeg', ['3'] = 'abcdg', ['4'] = 'bcfg',
  ['5'] = 'acdfg', ['6'] = 'acdefg', ['7'] = 'abc', ['8'] = 'abcdefg', ['9'] = 'abcdfg' }

local function seg_rects(ch, x, y, w, h, t)
  local s, out = SEG[ch] or '', {}
  local gt = y + h // 2 - t // 2
  local function add(c, rx, ry, rw, rh) if s:find(c, 1, true) then out[#out + 1] = { rx, ry, rw, rh } end end
  local up_y, up_h = y + t // 2 + 2, gt - y - 4
  local lo_y = gt + t // 2 + 2
  local lo_h = y + h - t // 2 - 2 - lo_y
  add('a', x + t, y, w - 2 * t, t)
  add('g', x + t, gt, w - 2 * t, t)
  add('d', x + t, y + h - t, w - 2 * t, t)
  add('f', x, up_y, t, up_h)
  add('b', x + w - t, up_y, t, up_h)
  add('e', x, lo_y, t, lo_h)
  add('c', x + w - t, lo_y, t, lo_h)
  return out
end

-- pen strokes on a 4 x 8 grid, one or more polylines per digit
local PEN = {
  ['0'] = { { 1, 0, 3, 0, 4, 1, 4, 7, 3, 8, 1, 8, 0, 7, 0, 1, 1, 0 } },
  ['1'] = { { 1, 2, 3, 0, 3, 8 } },
  ['2'] = { { 0, 1, 1, 0, 3, 0, 4, 1, 4, 3, 0, 8, 4, 8 } },
  ['3'] = { { 0, 0, 4, 0, 2, 3, 3, 3, 4, 4, 4, 7, 3, 8, 1, 8, 0, 7 } },
  ['4'] = { { 3, 8, 3, 0, 0, 6, 4, 6 } },
  ['5'] = { { 4, 0, 0, 0, 0, 4, 3, 4, 4, 5, 4, 7, 3, 8, 0, 8 } },
  ['6'] = { { 3, 0, 1, 0, 0, 1, 0, 7, 1, 8, 3, 8, 4, 7, 4, 5, 3, 4, 0, 4 } },
  ['7'] = { { 0, 0, 4, 0, 1, 8 } },
  ['8'] = { { 1, 0, 3, 0, 4, 1, 4, 3, 3, 4, 1, 4, 0, 5, 0, 7, 1, 8, 3, 8, 4, 7, 4, 5, 3, 4, 1, 4, 0, 3, 0, 1, 1, 0 } },
  ['9'] = { { 4, 4, 1, 4, 0, 3, 0, 1, 1, 0, 3, 0, 4, 1, 4, 7, 3, 8, 1, 8 } },
}

local SIZES = { S = 110, M = 140, L = 170 }

local function draw_digit(g, ch, x, y, w, h, style)
  if style == 'stroke' or style == 'pen_thin' then
    local lw = style == 'stroke' and math.max(4, h // 10) or math.max(3, h // 24)
    local ins = lw // 2 + 1
    for _, path in ipairs(PEN[ch] or {}) do
      local pts = {}
      for k = 1, #path, 2 do
        pts[#pts + 1] = math.floor(x + ins + path[k] * (w - 2 * ins) / 4 + 0.5)
        pts[#pts + 1] = math.floor(y + ins + path[k + 1] * (h - 2 * ins) / 8 + 0.5)
      end
      g:polyline(pts, { line_width = lw })
    end
    return
  end
  local t = (style == 'thin') and math.max(5, h // 16) or (style == 'outline' and h // 8 or h // 9)
  for _, r in ipairs(seg_rects(ch, x, y, w, h, t)) do
    if style == 'outline' then g:rect(r[1], r[2], r[3], r[4], { line_width = 2, radius = 3 })
    elseif style == 'rounded' then g:rect(r[1], r[2], r[3], r[4], { fill = true, radius = t // 2 })
    else g:rect(r[1], r[2], r[3], r[4], { fill = true }) end
  end
end

local function draw_dot(g, cx, cy, d, style)
  if style == 'outline' then g:rect(cx - d // 2, cy - d // 2, d, d, { line_width = 2 })
  elseif style == 'rounded' or style == 'stroke' or style == 'pen_thin' then g:circle(cx, cy, d // 2, { fill = true })
  else g:rect(cx - d // 2, cy - d // 2, d, d, { fill = true }) end
end

------------------------------------------------------------------ outline fonts
-- data/clockfont_<id>.txt (made by tools/make_clockfonts.py from free fonts): per character its
-- advance and its contours, '+' ink or '-' hole, in 1/1000 em, y up. Drawn with g:polygon.

local function load_font(id)
  if type(id) ~= 'string' or not id:match('^[a-z]+$') then return nil end
  local ok, s = pcall(function() return ctx.package:read('clockfont_' .. id .. '.txt') end)
  if not ok or type(s) ~= 'string' then return nil end
  local F = { raw = {}, glyphs = {} }
  for line in s:gmatch('[^\n]+') do
    if line:sub(1, 8) == '#metrics' then
      local a, b, c2, d = line:match('^#metrics\t(%-?%d+)\t(%-?%d+)\t(%-?%d+)\t(%-?%d+)')
      F.dig, F.cap, F.xh, F.desc = tonumber(a), tonumber(b), tonumber(c2), tonumber(d)
    elseif line:sub(1, 1) ~= '#' then
      local ch, rest = line:match('^([^\t]+)\t(.*)$')
      if ch then F.raw[ch] = rest end
    end
  end
  if not (F.dig and F.dig > 0 and F.cap and F.cap > 0) then return nil end
  return F
end

local function glyph(F, ch)
  local gl = F.glyphs[ch]
  if gl then return gl end
  local rest = F.raw[ch]
  if not rest then return nil end
  local adv, polys = rest:match('^(%-?%d+)\t?(.*)$')
  gl = { adv = tonumber(adv) or 0, polys = {} }
  for part in (polys or ''):gmatch('[^;]+') do
    local p = { ink = part:sub(1, 1) == '+', pts = {} }
    for n in part:sub(2):gmatch('%-?%d+') do p.pts[#p.pts + 1] = tonumber(n) end
    if #p.pts >= 6 then gl.polys[#gl.polys + 1] = p end
  end
  F.glyphs[ch] = gl
  return gl
end

-- the glyphs of a string with their x offsets (in font units)
local function layout(F, str)
  local out, x = {}, 0
  for ch in tostring(str):gmatch('[%z\1-\127\194-\244][\128-\191]*') do
    local gl = glyph(F, ch)
    if gl then out[#out + 1] = { gl = gl, x = x }; x = x + gl.adv
    else x = x + F.dig // 2 end
  end
  return out, x
end

local function ftext_width(F, str, s)
  local _, w = layout(F, str)
  return math.floor(w * s + 0.5)
end

local function poly_pts(p, x, y, s)              -- x left, y baseline, s pixels per font unit
  local out, a = {}, p.pts
  for k = 1, #a, 2 do
    out[#out + 1] = math.floor(x + a[k] * s + 0.5)
    out[#out + 1] = math.floor(y - a[k + 1] * s + 0.5)
  end
  return out
end

local function fill(g, pts, white) g:polygon(pts, { fill = true, color = white and 0 or 15 }) end

-- effect: solid | outline | shadow | pop (shadow with a heavier line; the halftone is drawn by the caller)
local function draw_ftext(g, F, str, x, y, s, effect, bold)
  local list = layout(F, str)
  local px = F.dig * s
  local lw = math.max(2, math.floor(px / 28 + 0.5))
  local function each(dx, dy, fn)
    for _, it in ipairs(list) do
      local gx = x + dx + it.x * s
      for _, p in ipairs(it.gl.polys) do fn(p, poly_pts(p, gx, y + dy, s)) end
    end
  end
  if effect == 'outline' then
    each(0, 0, function(_, pts) g:polygon(pts, { line_width = lw }) end)
  elseif effect == 'shadow' or effect == 'pop' then
    local off = math.max(3, math.floor(px / 16 + 0.5))
    if effect == 'pop' then lw = lw + 1 end
    each(off, off, function(p, pts) fill(g, pts, not p.ink) end)
    for _, it in ipairs(list) do                 -- glyph by glyph: a later glyph covers an earlier one
      local gx = x + it.x * s
      for _, p in ipairs(it.gl.polys) do if p.ink then fill(g, poly_pts(p, gx, y, s), true) end end
      for _, p in ipairs(it.gl.polys) do g:polygon(poly_pts(p, gx, y, s), { line_width = lw }) end
    end
  else
    for _, it in ipairs(list) do
      local gx = x + it.x * s
      for _, p in ipairs(it.gl.polys) do
        if p.ink then
          fill(g, poly_pts(p, gx, y, s), false)
          if bold then fill(g, poly_pts(p, gx + 1, y, s), false) end
        end
      end
      for _, p in ipairs(it.gl.polys) do if not p.ink then fill(g, poly_pts(p, gx, y, s), true) end end
    end
  end
end

------------------------------------------------------------------ weather

local WMO = { [0] = 'Clear sky', [1] = 'Mainly clear', [2] = 'Partly cloudy', [3] = 'Overcast', [45] = 'Fog',
  [48] = 'Rime fog', [51] = 'Light drizzle', [53] = 'Drizzle', [55] = 'Heavy drizzle', [56] = 'Freezing drizzle',
  [57] = 'Freezing drizzle', [61] = 'Light rain', [63] = 'Rain', [65] = 'Heavy rain', [66] = 'Freezing rain',
  [67] = 'Freezing rain', [71] = 'Light snow', [73] = 'Snow', [75] = 'Heavy snow', [77] = 'Snow grains',
  [80] = 'Rain showers', [81] = 'Rain showers', [82] = 'Heavy showers', [85] = 'Snow showers',
  [86] = 'Snow showers', [95] = 'Thunderstorm', [96] = 'Thunderstorm, hail', [99] = 'Thunderstorm, hail' }

local pending = false

local function now_sec() return math.floor(tonumber(clock().epoch_sec) or 0) end

-- the same request and record as the app's (index.lua weather_url / weather_rec): the current
-- weather, today's high and low, and for the meteogram 3 days of hours (hs = the first hour's
-- epoch; ht temperature, hp precipitation mm, hn snowfall cm) and the sunrises / sunsets (sr, ss)
local function fetch_weather(w)
  local u = string.format('https://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f', w.lat, w.lon)
    .. '&current=temperature_2m,weather_code,wind_speed_10m&hourly=temperature_2m,precipitation,snowfall'
    .. '&daily=temperature_2m_max,temperature_2m_min,sunrise,sunset&timezone=auto&timeformat=unixtime&forecast_days=3'
  if w.unit == 'F' then u = u .. '&temperature_unit=fahrenheit&wind_speed_unit=mph' end
  local ok, job = pcall(function()
    return ctx.net:request({ url = u, method = 'GET', timeout_ms = 20000 }, function(c, res)
      pending = false
      pcall(function()
        if type(res) ~= 'table' or res.ok == false or (tonumber(res.status) or 0) >= 400 then return end
        local d = ctx.json:decode(res.body)
        if type(d) ~= 'table' or type(d.current) ~= 'table' then return end
        local daily = type(d.daily) == 'table' and d.daily or {}
        local hourly = type(d.hourly) == 'table' and d.hourly or {}
        local function first(a) return type(a) == 'table' and tonumber(a[1]) or nil end
        local function nums(a, n)
          local o = {}
          if type(a) == 'table' then for k = 1, math.min(#a, n) do o[k] = tonumber(a[k]) or 0 end end
          return o
        end
        ctx.storage:write('weather.json', ctx.json:encode({ place = w.name, t = tonumber(d.current.temperature_2m),
          code = tonumber(d.current.weather_code), wind = tonumber(d.current.wind_speed_10m),
          hi = first(daily.temperature_2m_max), lo = first(daily.temperature_2m_min), unit = w.unit, at = now_sec(),
          hs = first(hourly.time), ht = nums(hourly.temperature_2m, 80), hp = nums(hourly.precipitation, 80),
          hn = nums(hourly.snowfall, 80), sr = nums(daily.sunrise, 8), ss = nums(daily.sunset, 8) }))
      end)
      pcall(function() ctx:invalidate() end)
    end)
  end)
  pending = ok and job ~= nil
end

------------------------------------------------------------------ meteogram

local SHORT_DAYS = { 'Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat' }
local METEO_H = 182                              -- header 26, sun times 22, plot 110, hour labels 24

-- the reader's offset from UTC, from its clock (the hour labels match the clock on the screen)
local function local_off(t)
  local e, h = tonumber(t.epoch_sec), tonumber(t.hour)
  if not (e and h) then return 0 end
  local d = (h * 3600 + (tonumber(t.minute) or 0) * 60 + (tonumber(t.second) or 0) - math.floor(e) % 86400) % 86400
  d = math.floor(d / 900 + 0.5) * 900
  if d > 43200 then d = d - 86400 end
  return d
end

local function hhmm(ep, off) local s = (math.floor(ep) + off) % 86400; return string.format('%02d:%02d', s // 3600, s % 3600 // 60) end

-- the next `hours` hours from the hour now: a temperature curve over precipitation bars (rain
-- solid, snow dotted), nights shaded with dots, sunrise and sunset times above. X, Y top left,
-- WD wide, METEO_H high. False without hourly data.
local function draw_meteogram(g, wj, hours, X, Y, WD, now, off, FS, header)
  local ht, hp, hn, t0 = wj.ht, wj.hp or {}, wj.hn or {}, tonumber(wj.hs)
  if type(ht) ~= 'table' or not t0 or #ht < 2 then return false end
  local i0 = math.max(1, math.floor((now - t0) / 3600) + 1)
  local n = math.min(hours + 1, #ht - i0 + 1)
  if n < 4 then return false end
  local e0, e1 = t0 + (i0 - 1) * 3600, t0 + (i0 + n - 2) * 3600
  local px, pw = X + 36, WD - 36
  local py, ph = Y + 26 + 22, 110
  local base = py + ph
  local function ex(ep) return math.floor(px + (ep - e0) * pw / (e1 - e0) + 0.5) end
  local function ix(i) return ex(t0 + (i - 1) * 3600) end

  -- nights: before the first sunrise, between each sunset and the next sunrise, after the last sunset
  local sr, ss = type(wj.sr) == 'table' and wj.sr or {}, type(wj.ss) == 'table' and wj.ss or {}
  local edges = { -math.huge }
  for k = 1, math.max(#sr, #ss) do
    edges[#edges + 1] = tonumber(sr[k]) or math.huge
    edges[#edges + 1] = tonumber(ss[k]) or math.huge
  end
  edges[#edges + 1] = math.huge
  for k = 1, #edges - 1, 2 do
    local a, b = math.max(edges[k], e0), math.min(edges[k + 1], e1)
    if b > a then g:pattern(ex(a), py, ex(b) - ex(a), ph, { kind = 'dot', density = 12 }) end
  end
  -- sunrise / sunset times above the plot
  local last_r = -1000
  for k = 2, #edges - 1 do
    local ep = edges[k]
    if ep > e0 and ep < e1 then
      local x = ex(ep)
      local label = hhmm(ep, off)
      local lw = mw(FS, label) + 14               -- a triangle (up: sunrise, down: sunset), then the time
      local lx = math.max(px, last_r + 8, math.min(px + pw - lw, x - lw // 2))
      if lx + lw <= px + pw + 2 then
        local cy = Y + 26 + 10
        if k % 2 == 0 then g:polygon({ lx, cy + 4, lx + 10, cy + 4, lx + 5, cy - 4 }, { fill = true })
        else g:polygon({ lx, cy - 4, lx + 10, cy - 4, lx + 5, cy + 4 }, { fill = true }) end
        g:text(lx + 14, Y + 26, label, { font = FS })
        last_r = lx + lw
      end
      g:line(x, py - 3, x, py + 4, { line_width = 2 })
    end
  end

  -- precipitation (the hour before each point)
  local pmax, rain, snow = 2, 0, 0
  for i = i0 + 1, i0 + n - 1 do
    pmax = math.max(pmax, tonumber(hp[i]) or 0)
    if (tonumber(hn[i]) or 0) > 0 then snow = snow + hn[i] else rain = rain + (tonumber(hp[i]) or 0) end
  end
  local bw = math.max(2, pw // (n - 1) - 2)
  for i = i0 + 1, i0 + n - 1 do
    local p = tonumber(hp[i]) or 0
    if p > 0.04 then
      local h = math.max(2, math.floor(p / pmax * ph * 0.45 + 0.5))
      local x = (ix(i - 1) + ix(i)) // 2 - bw // 2
      if (tonumber(hn[i]) or 0) > 0 then
        g:rect(x, base - h, bw, h, { fill = true, color = 0 })
        g:pattern(x, base - h, bw, h, { kind = 'dot', density = 50 })
        g:rect(x, base - h, bw, h, { line_width = 1 })
      else
        g:rect(x, base - h, bw, h, { fill = true })
      end
    end
  end

  -- temperature
  local tmin, tmax = math.huge, -math.huge
  for i = i0, i0 + n - 1 do
    local v = tonumber(ht[i]) or 0
    tmin, tmax = math.min(tmin, v), math.max(tmax, v)
  end
  local lo, hi = math.floor(tmin), math.ceil(tmax)
  if hi - lo < 4 then local mid = (hi + lo) / 2; lo, hi = math.floor(mid - 2), math.ceil(mid + 2) end
  local function vy(v) return math.floor(py + 6 + (hi - v) * (ph - 12) / (hi - lo) + 0.5) end
  if lo < 0 and hi > 0 then g:pattern(px, vy(0), pw, 1, { kind = 'dot', density = 50 }) end
  local pts = {}
  for i = i0, i0 + n - 1 do pts[#pts + 1] = ix(i); pts[#pts + 1] = vy(tonumber(ht[i]) or 0) end
  g:polyline(pts, { line_width = 7, color = 0 })             -- a white edge, so the curve stays clear over bars
  g:polyline(pts, { line_width = 3 })
  local deg = '\194\176'
  g:text(px - 6, vy(hi) - 10, hi .. deg, { font = FS, align = 'right' })
  g:text(px - 6, vy(lo) - 10, lo .. deg, { font = FS, align = 'right' })

  -- frame and hour labels: every 3 hours for 24, else every 6; the day's name at midnight
  g:line(px, py, px, base, { line_width = 1 })
  g:line(px, base, px + pw, base, { line_width = 2 })
  local every = n <= 25 and 3 or 6
  for i = i0, i0 + n - 1 do
    local ep = t0 + (i - 1) * 3600
    local lh = (math.floor(ep) + off) // 3600 % 24
    if lh % every == 0 then
      local x = ix(i)
      local label = lh == 0 and (SHORT_DAYS[((math.floor(ep) + off) // 86400 + 4) % 7 + 1]) or tostring(lh)
      g:line(x, base, x, base + 4, { line_width = 1 })
      if lh == 0 then g:pattern(x, py, 1, ph, { kind = 'dot', density = 50 }) end
      local lw = mw(FS, label)
      if x - lw // 2 >= px - 4 and x + lw // 2 <= px + pw + 4 then
        g:text(x, base + 4, label, { font = FS, align = 'center', bold = lh == 0 })
      end
    end
  end
  local tot = {}
  if rain >= 0.1 then tot[#tot + 1] = string.format('rain %.1f mm', rain) end
  if snow >= 0.1 then tot[#tot + 1] = string.format('snow %.1f cm', snow) end
  local totw = 0
  if #tot > 0 then
    local s = table.concat(tot, ', ')
    totw = mw(FS, s) + 12
    g:text(X + WD, Y, s, { font = FS, align = 'right' })
  end
  -- header: a list of ever shorter versions; the first that fits
  local hd = header[#header]
  for _, h in ipairs(header) do if mw(FS, h, true) <= WD - totw then hd = h; break end end
  g:text(X, Y, ellipsize(FS, hd, WD - totw, true), { font = FS, bold = true })
  return true
end

------------------------------------------------------------------ session

local DAYS = { 'Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday' }
local MONTHS = { 'January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September',
  'October', 'November', 'December' }

local function ago(t, now)
  if not t or t <= 0 or not now then return '' end
  local d = math.max(0, now - t)
  if d < 3600 then return math.max(1, d // 60) .. 'm ago' end
  if d < 86400 then return d // 3600 .. 'h ago' end
  return d // 86400 .. 'd ago'
end

local function rnd(v) return math.floor(v + 0.5) end

function on_load()
  pcall(function()
    local data = jload('lock.json')
    local w = data and data.weather
    if not (w and w.on and tonumber(w.lat) and tonumber(w.lon) and ctx.net) then return end
    local wj = jload('weather.json')
    local fresh = wj and wj.place == w.name and wj.unit == w.unit and now_sec() - (tonumber(wj.at) or 0) < 1500
      and (w.view ~= 'graph' or tonumber(wj.hs) ~= nil)          -- a record from before the meteogram
    if not fresh then fetch_weather(w) end
  end)
end
function on_input() return false end

function on_draw(c, g)
  if not g then return end
  local ok, err = pcall(function()
    g:clear(0)
    local FS, FM, FL = font('small'), font('medium'), font('large')
    local data = jload('lock.json') or {}
    local ck = type(data.clock) == 'table' and data.clock or {}
    local style = type(ck.style) == 'string' and ck.style or 'segments'
    local CF                                     -- an outline font ('f:<id>'), else built-in digits
    if style:sub(1, 2) == 'f:' then CF = load_font(style:sub(3)); if not CF then style = 'segments' end end
    local effect = ck.effect or 'solid'
    local pos = ({ left = 'left', right = 'right' })[ck.pos] or 'center'
    local side = ck.date_pos == 'side' and pos ~= 'center'
    local M = 24                                 -- side margin
    local dh = SIZES[ck.size] or SIZES.L
    local DF = ({ small = FS, medium = FM, large = FL })[ck.date_size] or FL
    local dlh = ({ small = 20, medium = 24, large = 30 })[ck.date_size] or 30
    local DFONT = (CF and ck.date_font ~= 'system') and CF or nil
    local dcap = ({ small = 14, medium = 18, large = 23 })[ck.date_size] or 23
    local ds = DFONT and dcap / DFONT.cap
    local w = type(data.weather) == 'table' and data.weather or {}
    local wj = w.on and jload('weather.json') or nil
    if wj and not tonumber(wj.t) then wj = nil end

    local t = clock()
    local hh, mm = tonumber(t.hour) or 0, tonumber(t.minute) or 0
    local suffix
    if t.hour12 == true then suffix = hh < 12 and 'AM' or 'PM'; hh = hh % 12; if hh == 0 then hh = 12 end end
    local s = string.format('%02d%02d', hh, mm)
    local tstr = string.format(suffix and '%d:%02d' or '%02d:%02d', hh, mm)
    local sw = suffix and (mw(FS, suffix) + 8) or 0
    local shadow = CF and (effect == 'shadow' or effect == 'pop')
    local function time_w(h)
      if CF then return ftext_width(CF, tstr, h / CF.dig) + (shadow and math.max(3, h // 16) or 0) + sw end
      return 4 * (h * 52 // 100) + 2 * (h // 12) + h // 4 + sw
    end
    while dh > 50 and time_w(dh) > W - 2 * M do dh = dh * 9 // 10 end

    -- the date: one line below the time, or three lines beside it
    local wd, mo, dd, yy = tonumber(t.weekday), tonumber(t.month), tonumber(t.day), tonumber(t.year)
    local function date_lines(beside)
      if not (wd and mo and dd) then return {} end
      if beside then return { DAYS[wd + 1] or '', dd .. ' ' .. (MONTHS[mo] or ''), yy and tostring(yy) or nil } end
      return { (DAYS[wd + 1] or '') .. ', ' .. dd .. ' ' .. (MONTHS[mo] or '') .. (yy and (' ' .. yy) or '') }
    end
    local function dline_w(str) if DFONT then return ftext_width(DFONT, str, ds) end return mw(DF, str, ck.date_bold) end
    local function lines_w(list) local m = 0; for _, l in ipairs(list) do m = math.max(m, dline_w(l)) end; return m end
    local dlines = date_lines(side)
    if side then                                 -- make room: a smaller clock, else the date goes below
      while dh > 60 and time_w(dh) + 20 + lines_w(dlines) > W - 2 * M do dh = dh * 9 // 10 end
      if time_w(dh) + 20 + lines_w(dlines) > W - 2 * M then side = false; dlines = date_lines(false) end
    end
    if DFONT and not side and lines_w(dlines) > W - 2 * M then ds = ds * (W - 2 * M) / lines_w(dlines) end
    if DFONT then dlh = math.floor(DFONT.cap * ds + 0.5) + math.floor(-(DFONT.desc or -200) * ds + 0.5) + 6 end
    local dateh = #dlines * dlh

    -- the top block, centred in the top half
    local top_h = side and math.max(dh, dateh) or (dh + 22 + dateh)
    local graph = w.on and w.view == 'graph'     -- the meteogram goes to the bottom half
    local block = top_h + ((w.on and not graph) and 78 or 0)
    -- with the meteogram (which takes room from the bottom half) the clock gets only the height it
    -- needs, and the line between the halves moves up: the snippet gets the rest
    local MID = graph and math.min(MID, math.max(200, block + 72)) or MID
    local y = math.max(16, (MID - 10 - block) // 2)
    local tw = time_w(dh)
    local tx = pos == 'left' and M or (pos == 'right' and W - M - tw or (W - tw) // 2)
    local ty = side and y + math.max(0, (dateh - dh) // 2) or y

    if CF then
      if effect == 'pop' then g:pattern(tx - 10, ty - 10, tw + 20, dh + 20, { kind = 'dot', density = 30 }) end
      draw_ftext(g, CF, tstr, tx, ty + dh, dh / CF.dig, effect)
    else
      local dw = dh * 52 // 100
      local gap, colon = dh // 12, dh // 4
      local x = tx
      for k = 1, 4 do
        draw_digit(g, s:sub(k, k), x, ty, dw, dh, style)
        x = x + dw + (k == 2 and 0 or gap)
        if k == 2 then
          local d = math.max(8, dh // 12)
          draw_dot(g, x + colon // 2, ty + dh // 3, d, style)
          draw_dot(g, x + colon // 2, ty + 2 * dh // 3, d, style)
          x = x + colon
        end
      end
    end
    if suffix then g:text(tx + tw - sw + 8, ty + dh - 20, suffix, { font = FS }) end

    -- anchor and alignment of the date (and the weather): below the time they follow its position;
    -- beside it they keep to the other edge
    local ax, al
    if side then ax, al = (pos == 'left' and W - M or M), (pos == 'left' and 'right' or 'left')
    else ax, al = (pos == 'left' and M or (pos == 'right' and W - M or W // 2)), pos end
    local function draw_dline(str, top)
      if DFONT then
        local wv = ftext_width(DFONT, str, ds)
        local lx = al == 'center' and ax - wv // 2 or (al == 'right' and ax - wv or ax)
        draw_ftext(g, DFONT, str, lx, top + math.floor(DFONT.cap * ds + 0.5), ds, 'solid', ck.date_bold == true)
      else
        g:text(ax, top, ellipsize(DF, str, W - 2 * M, ck.date_bold),
          { font = DF, align = al ~= 'left' and al or nil, bold = ck.date_bold == true })
      end
    end
    local dy = side and y + math.max(0, (dh - dateh) // 2) or y + dh + 22
    for _, l in ipairs(dlines) do draw_dline(l, dy); dy = dy + dlh end
    y = y + top_h

    if w.on and not graph then
      y = y + 16
      local wx, wa = (pos == 'left' and M or (pos == 'right' and W - M or W // 2)), (pos ~= 'left' and pos or nil)
      if wj then
        local deg = '\194\176'
        local line1 = rnd(wj.t) .. deg .. '  ' .. (WMO[tonumber(wj.code) or -1] or '')
        g:text(wx, y, ellipsize(FL, line1, W - 40, true), { font = FL, bold = true, align = wa })
        local parts = { tostring(wj.place or w.name or '') }
        if tonumber(wj.hi) and tonumber(wj.lo) then parts[#parts + 1] = 'High ' .. rnd(wj.hi) .. deg .. ' Low ' .. rnd(wj.lo) .. deg end
        if tonumber(wj.wind) then parts[#parts + 1] = 'Wind ' .. rnd(wj.wind) .. (wj.unit == 'F' and ' mph' or ' km/h') end
        g:text(wx, y + 38, ellipsize(FS, table.concat(parts, '  \194\183  '), W - 40), { font = FS, align = wa })
      else
        g:text(wx, y + 10, w.name and ('Weather for ' .. w.name .. ': waiting for Wi-Fi') or 'Weather: choose a place in the app',
          { font = FS, align = wa })
      end
    end
    g:line(24, MID - 6, W - 24, MID - 6, { line_width = 3 })
    local now = tonumber(t.epoch_sec) or 0

    -- the bottom half: the news snippet, with the meteogram above it or at the bottom
    local top, bottom = MID + 14, H - 40
    if graph then
      local at_bottom = w.gpos == 'bottom'
      local gy = at_bottom and (H - METEO_H - 16) or (MID + 10)
      local deg = '\194\176'
      local place = tostring(wj and (wj.place or w.name) or w.name or '')
      local header = { place }
      if wj then
        header = { rnd(wj.t) .. deg .. ' ' .. (WMO[tonumber(wj.code) or -1] or '') .. '  \194\183  ' .. place,
          rnd(wj.t) .. deg .. '  \194\183  ' .. place }
      end
      local hours = ({ [24] = 24, [36] = 36, [48] = 48 })[tonumber(w.hours) or 24] or 24
      local drawn = wj and draw_meteogram(g, wj, hours, 24, gy, W - 48, now, local_off(t), FS, header)
      local gh = METEO_H
      if not drawn then                          -- no hourly data yet: one line instead
        gh = 30
        if at_bottom then gy = H - 40 end
        local msg = not w.name and 'Weather: choose a place in the app'
          or (wj and ('Weather for ' .. w.name .. ': the forecast is out of date (needs Wi-Fi)')
          or ('Weather for ' .. w.name .. ': not loaded yet (needs Wi-Fi)'))
        g:text(24, gy + 4, ellipsize(FS, msg, W - 48), { font = FS })
      end
      if at_bottom then bottom = gy - 16
      else
        top = gy + gh + 12
        g:line(24, top - 6, W - 24, top - 6, { line_width = 1 })
        top = top + 6
      end
    end

    local list = type(data.items) == 'table' and data.items or {}
    if #list == 0 then
      local yy2 = top + (graph and 10 or 106)
      for _, l in ipairs(wrap('Ink News: open the app with Wi-Fi to load news for the lock screen.', FM, W - 60, false, 4)) do
        g:text(W // 2, yy2, l, { font = FM, align = 'center' }); yy2 = yy2 + 30
      end
      return
    end
    local every = math.max(1, tonumber(data.every) or 15) * 60
    local it = list[(now // every) % #list + 1]
    local ty = top
    local label = table.concat({ tostring(it.cat or ''):upper(), tostring(it.src or ''), ago(tonumber(it.d), now) }, '  \194\183  ')
    g:text(28, ty, ellipsize(FS, label, W - 56), { font = FS, bold = true })
    ty = ty + 32
    local tl = math.max(1, math.min(graph and 5 or 4, (bottom - ty) // 34))
    for _, l in ipairs(wrap(it.t, FL, W - 56, true, tl)) do g:text(28, ty, l, { font = FL, bold = true }); ty = ty + 34 end
    ty = ty + 10
    local n = math.max(0, (bottom - ty) // 27)
    if n > 0 then
      for _, l in ipairs(wrap(it.s, FM, W - 56, false, n)) do g:text(28, ty, l, { font = FM }); ty = ty + 27 end
    end
    if not (graph and w.gpos == 'bottom') then g:text(W - 28, H - 30, 'Ink News', { font = FS, align = 'right' }) end
  end)
  if not ok then pcall(function() g:text(10, 760, 'lock error: ' .. tostring(err):sub(1, 50)) end) end
  if not pending then pcall(function() ctx.lock:done() end) end
end
