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

------------------------------------------------------------------ weather

local WMO = { [0] = 'Clear sky', [1] = 'Mainly clear', [2] = 'Partly cloudy', [3] = 'Overcast', [45] = 'Fog',
  [48] = 'Rime fog', [51] = 'Light drizzle', [53] = 'Drizzle', [55] = 'Heavy drizzle', [56] = 'Freezing drizzle',
  [57] = 'Freezing drizzle', [61] = 'Light rain', [63] = 'Rain', [65] = 'Heavy rain', [66] = 'Freezing rain',
  [67] = 'Freezing rain', [71] = 'Light snow', [73] = 'Snow', [75] = 'Heavy snow', [77] = 'Snow grains',
  [80] = 'Rain showers', [81] = 'Rain showers', [82] = 'Heavy showers', [85] = 'Snow showers',
  [86] = 'Snow showers', [95] = 'Thunderstorm', [96] = 'Thunderstorm, hail', [99] = 'Thunderstorm, hail' }

local pending = false

local function now_sec() return math.floor(tonumber(clock().epoch_sec) or 0) end

local function fetch_weather(w)
  local u = string.format('https://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f', w.lat, w.lon)
    .. '&current=temperature_2m,weather_code,wind_speed_10m&daily=temperature_2m_max,temperature_2m_min'
    .. '&timezone=auto&forecast_days=1'
  if w.unit == 'F' then u = u .. '&temperature_unit=fahrenheit&wind_speed_unit=mph' end
  local ok, job = pcall(function()
    return ctx.net:request({ url = u, method = 'GET', timeout_ms = 20000 }, function(c, res)
      pending = false
      pcall(function()
        if type(res) ~= 'table' or res.ok == false or (tonumber(res.status) or 0) >= 400 then return end
        local d = ctx.json:decode(res.body)
        if type(d) ~= 'table' or type(d.current) ~= 'table' then return end
        local daily = type(d.daily) == 'table' and d.daily or {}
        local function first(a) return type(a) == 'table' and tonumber(a[1]) or nil end
        ctx.storage:write('weather.json', ctx.json:encode({ place = w.name, t = tonumber(d.current.temperature_2m),
          code = tonumber(d.current.weather_code), wind = tonumber(d.current.wind_speed_10m),
          hi = first(daily.temperature_2m_max), lo = first(daily.temperature_2m_min), unit = w.unit, at = now_sec() }))
      end)
      pcall(function() ctx:invalidate() end)
    end)
  end)
  pending = ok and job ~= nil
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
    local style = ck.style or 'segments'
    local dh = SIZES[ck.size] or SIZES.L
    local DF = ({ small = FS, medium = FM, large = FL })[ck.date_size] or FL
    local dlh = ({ small = 20, medium = 24, large = 30 })[ck.date_size] or 30
    local w = type(data.weather) == 'table' and data.weather or {}
    local wj = w.on and jload('weather.json') or nil
    if wj and not tonumber(wj.t) then wj = nil end

    -- the top block, centred in the top half
    local block = dh + 22 + dlh + (w.on and 78 or 0)
    local y = math.max(16, (MID - 10 - block) // 2)

    local t = clock()
    local hh, mm = tonumber(t.hour) or 0, tonumber(t.minute) or 0
    local suffix
    if t.hour12 == true then suffix = hh < 12 and 'AM' or 'PM'; hh = hh % 12; if hh == 0 then hh = 12 end end
    local s = string.format('%02d%02d', hh, mm)
    local dw = dh * 52 // 100
    local gap, colon = dh // 12, dh // 4
    local x = (W - (4 * dw + 2 * gap + colon)) // 2
    for k = 1, 4 do
      draw_digit(g, s:sub(k, k), x, y, dw, dh, style)
      x = x + dw + (k == 2 and 0 or gap)
      if k == 2 then
        local d = math.max(8, dh // 12)
        draw_dot(g, x + colon // 2, y + dh // 3, d, style)
        draw_dot(g, x + colon // 2, y + 2 * dh // 3, d, style)
        x = x + colon
      end
    end
    if suffix then g:text(W - 24, y + dh - 20, suffix, { font = FS, align = 'right' }) end
    y = y + dh + 22

    local wd, mo, dd, yy = tonumber(t.weekday), tonumber(t.month), tonumber(t.day), tonumber(t.year)
    if wd and mo and dd then
      local date = (DAYS[wd + 1] or '') .. ', ' .. dd .. ' ' .. (MONTHS[mo] or '') .. (yy and (' ' .. yy) or '')
      g:text(W // 2, y, ellipsize(DF, date, W - 32, ck.date_bold), { font = DF, align = 'center', bold = ck.date_bold == true })
    end
    y = y + dlh

    if w.on then
      y = y + 16
      if wj then
        local deg = '\194\176'
        local line1 = rnd(wj.t) .. deg .. '  ' .. (WMO[tonumber(wj.code) or -1] or '')
        g:text(W // 2, y, ellipsize(FL, line1, W - 40, true), { font = FL, bold = true, align = 'center' })
        local parts = { tostring(wj.place or w.name or '') }
        if tonumber(wj.hi) and tonumber(wj.lo) then parts[#parts + 1] = 'High ' .. rnd(wj.hi) .. deg .. ' Low ' .. rnd(wj.lo) .. deg end
        if tonumber(wj.wind) then parts[#parts + 1] = 'Wind ' .. rnd(wj.wind) .. (wj.unit == 'F' and ' mph' or ' km/h') end
        g:text(W // 2, y + 38, ellipsize(FS, table.concat(parts, '  \194\183  '), W - 40), { font = FS, align = 'center' })
      else
        g:text(W // 2, y + 10, w.name and ('Weather for ' .. w.name .. ': waiting for Wi-Fi') or 'Weather: choose a place in the app',
          { font = FS, align = 'center' })
      end
    end
    g:line(24, MID - 6, W - 24, MID - 6, { line_width = 3 })

    local list = type(data.items) == 'table' and data.items or {}
    if #list == 0 then
      local yy2 = MID + 120
      for _, l in ipairs(wrap('Ink News: open the app with Wi-Fi to load news for the lock screen.', FM, W - 60, false, 4)) do
        g:text(W // 2, yy2, l, { font = FM, align = 'center' }); yy2 = yy2 + 30
      end
      return
    end
    local every = math.max(1, tonumber(data.every) or 15) * 60
    local now = tonumber(t.epoch_sec) or 0
    local it = list[(now // every) % #list + 1]
    local ty = MID + 14
    local label = table.concat({ tostring(it.cat or ''):upper(), tostring(it.src or ''), ago(tonumber(it.d), now) }, '  \194\183  ')
    g:text(28, ty, ellipsize(FS, label, W - 56), { font = FS, bold = true })
    ty = ty + 32
    for _, l in ipairs(wrap(it.t, FL, W - 56, true, 4)) do g:text(28, ty, l, { font = FL, bold = true }); ty = ty + 34 end
    ty = ty + 10
    local n = math.max(0, (H - 40 - ty) // 27)
    if n > 0 then
      for _, l in ipairs(wrap(it.s, FM, W - 56, false, n)) do g:text(28, ty, l, { font = FM }); ty = ty + 27 end
    end
    g:text(W - 28, H - 30, 'Ink News', { font = FS, align = 'right' })
  end)
  if not ok then pcall(function() g:text(10, 760, 'lock error: ' .. tostring(err):sub(1, 50)) end) end
  if not pending then pcall(function() ctx.lock:done() end) end
end
