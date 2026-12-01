-- Ink News: an RSS / Atom reader for the X4 Pro.
-- Main screen: news cards (2-3 short ones, or one with a picture), paged with the side buttons or a
-- swipe; bottom bar: pages, filter, favourites, pinned. Tap a card to read it. Menu (top right):
-- Settings (sources + categories, refresh, lock screen, storage), Refresh now, Mark all read.
--
-- Storage (ctx.storage, names [a-z0-9._-]):
--   settings.json  sources, refresh rate, lock screen and storage settings
--   flags.json     read / fav / pin marks;  saved.json  copies of favourite and pinned items
--   f-<sid>.json   cached items of one source;  b-<id>.txt  article text;  i-<id>.jpg  picture
--   lock.json      snippets for lockscreen.lua

-- screen size and the layout derived from it: portrait 480x800 or landscape 800x480
-- (cfg.screen); apply_screen() sets them again after a turn
local W, H = 480, 800
-- TOP_H: the header, from the top edge; its contents start 8 px down because the reader's bezel
-- covers the top rows of the panel
local TOP_H, NAV_Y = 66, 718
local CY, CH = TOP_H + 8, NAV_Y - TOP_H - 16      -- content area
local CX, CW = 12, W - 24
local IMG_W, IMG_H = 432, 340      -- picture width; IMG_H: the box shown while a picture is unknown
-- req_h: tallest picture fetched (portrait ones grow until the text);
-- art_text: an article's first page keeps 3 text lines under the picture
local PIC = { req_h = 640, art_text = 3 * 28 }
local UA = 'InkNews/0.1 (Xteink X4; +rss)'

local CATS = { 'news', 'tech', 'science', 'business', 'culture', 'sports', 'gaming', 'reddit', 'comics', 'weather', 'custom' }
local CAT_LABEL = { news = 'News', tech = 'Tech', science = 'Science', business = 'Business', culture = 'Culture',
  sports = 'Sports', gaming = 'Gaming', reddit = 'Reddit', comics = 'Comics', weather = 'Weather', custom = 'Custom' }

-- the sources a new install starts with (all of them); data/catalog.tsv holds ~250 more to pick from
local SUGGEST = {
  { title = 'CNN International', url = 'http://rss.cnn.com/rss/edition_world.rss', cat = 'news' },
  { title = 'BBC World', url = 'https://feeds.bbci.co.uk/news/world/rss.xml', cat = 'news' },
  { title = 'Ars Technica', url = 'https://feeds.arstechnica.com/arstechnica/index', cat = 'tech' },
  { title = 'IGN', url = 'https://feeds.feedburner.com/ign/all', cat = 'gaming' },
  { title = 'xkcd', url = 'https://xkcd.com/rss.xml', cat = 'comics' },
  { title = 'London', url = 'https://weather-broker-cdn.api.bbci.co.uk/en/forecast/rss/3day/2643743', cat = 'weather' },
}
local DEFAULT_SOURCES = { 1, 2, 3, 4, 5, 6 }

local REFRESH_OPTS = { 0, 15, 30, 60, 180, 360, 720, 1440 }
local CACHE_OPTS = { 10, 20, 30, 50 }
local PIN_OPTS = { 10, 25, 50, 100 }
local LOCK_EVERY_OPTS = { 5, 15, 30, 60, 180 }

------------------------------------------------------------------ small helpers

local function font(n) local ok, f = pcall(function() return ctx.fonts[n] end); return ok and f or nil end
local FS, FM, FL
local BOLD = { bold = true }

local function mw(f, s, bold)
  local ok, w = pcall(function() return f:measure(s, bold and BOLD or nil) end)
  if ok and type(w) == 'number' then return w end
  return #s * 11
end

local function refresh() pcall(function() ctx:invalidate() end) end
local function log(s) pcall(function() ctx.log:info(tostring(s)) end) end
local function toast(s) pcall(function() ctx.dialog:toast(s) end) end
local function extend() pcall(function() ctx.budget:extend() end) end

-- valid UTF-8 without control characters (g:text refuses anything else)
local function clean(s)
  s = tostring(s or ''):gsub('[%z\1-\8\11\12\14-\31\127]', '')
  for _ = 1, 100 do
    local n, bad = utf8.len(s)
    if n then return s end
    s = s:sub(1, bad - 1) .. s:sub(bad + 1)
  end
  return (s:gsub('[\128-\255]', ''))
end

local function hash(s)
  local h = 5381
  for i = 1, #s do h = (h * 33 + s:byte(i)) & 0x7fffffff end
  return string.format('%08x', h)
end

local function sread(name)
  local ok, s = pcall(function() return ctx.storage:read(name) end)
  return (ok and type(s) == 'string') and s or nil
end
-- a write that fails (the 512-file quota is full: a new file cannot be made) frees cached
-- pictures and article texts (PIC.make_room) and is tried once more
local function swrite(name, s)
  local function try()
    local ok, r, e = pcall(function() return ctx.storage:write(name, s) end)
    if not ok or (r == nil and e) then return false, tostring(ok and e or r) end
    return true
  end
  local ok, err = try()
  if not ok and PIC.make_room and PIC.make_room(true) then ok, err = try() end
  if not ok then log('write ' .. name .. ': ' .. err) end
  return ok
end
local function sremove(name) pcall(function() ctx.storage:remove(name) end) end
local function jdec(s)
  if not s then return nil end
  local ok, v = pcall(function() return ctx.json:decode(s) end)
  return ok and v or nil
end
local function jenc(v)
  local ok, s = pcall(function() return ctx.json:encode(v) end)
  return ok and s or nil
end
local function jload(name) local v = jdec(sread(name)); return type(v) == 'table' and v or nil end
local function jsave(name, v) local s = jenc(v); return s ~= nil and swrite(name, s) end

local function clock()
  local ok, t = pcall(function() return ctx.clock:now() end)
  return (ok and type(t) == 'table') and t or {}
end
local function now() return math.floor(tonumber(clock().epoch_sec) or 0) end
local function offset_min()
  local t = clock()
  if tonumber(t.offset_minutes) then return math.floor(t.offset_minutes) end
  if tonumber(t.local_sec) and tonumber(t.epoch_sec) then return (t.local_sec - t.epoch_sec) // 60 end
  return 0
end

-- civil date from days since 1970 (Howard Hinnant)
local function civil(z)
  z = z + 719468
  local era = (z >= 0 and z or z - 146096) // 146097
  local doe = z - era * 146097
  local yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
  local doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
  local mp = (5 * doy + 2) // 153
  local d = doy - (153 * mp + 2) // 5 + 1
  local m = mp + (mp < 10 and 3 or -9)
  return yoe + era * 400 + (m <= 2 and 1 or 0), m, d
end
local function days_from(y, m, d)
  y = (m <= 2) and (y - 1) or y
  local era = (y >= 0 and y or y - 399) // 400
  local yoe = y - era * 400
  local doy = (153 * (m + (m > 2 and -3 or 9)) + 2) // 5 + d - 1
  return era * 146097 + yoe * 365 + yoe // 4 - yoe // 100 + doy - 719468
end
local MON = { 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec' }

local function ago(t)
  if not t or t <= 0 then return '' end
  local d = now() - t
  if d < 0 then d = 0 end
  if d < 3600 then return math.max(1, d // 60) .. 'm ago' end
  if d < 86400 then return d // 3600 .. 'h ago' end
  if d < 7 * 86400 then return d // 86400 .. 'd ago' end
  local y, m, dd = civil((t + offset_min() * 60) // 86400)
  return dd .. ' ' .. MON[m] .. ' ' .. y
end
local function hhmm(t)
  local l = t + offset_min() * 60
  return string.format('%02d:%02d', l % 86400 // 3600, l % 3600 // 60)
end

local function ellipsize(f, s, maxw, bold)
  if mw(f, s, bold) <= maxw then return s end
  local t = s
  while #t > 0 and mw(f, t .. '\226\128\166', bold) > maxw do t = t:gsub('[%z\1-\127\192-\255][\128-\191]*$', '') end
  return (t:gsub('%s+$', '')) .. '\226\128\166'
end

-- word wrap; returns lines (and true when cut at maxlines, the last line ending in an ellipsis)
local function wrap(s, f, maxw, bold, maxlines)
  local out = {}
  local function push(l)
    out[#out + 1] = l
    return maxlines and #out >= maxlines
  end
  local full = false
  for para in (tostring(s) .. '\n'):gmatch('([^\n]*)\n') do
    local line = ''
    for word in para:gmatch('[^ ]+') do
      local cand = line == '' and word or (line .. ' ' .. word)
      if mw(f, cand, bold) <= maxw then
        line = cand
      else
        if line ~= '' then if push(line) then full = true; break end end
        line = word
        while mw(f, line, bold) > maxw do
          local cut = ''
          for ch in line:gmatch(utf8.charpattern) do
            if mw(f, cut .. ch, bold) > maxw then break end
            cut = cut .. ch
          end
          if cut == '' then break end
          if push(cut) then full = true; break end
          line = line:sub(#cut + 1)
        end
        if full then break end
      end
    end
    if full then break end
    if push(line) then full = true; break end
  end
  if full then
    -- is there more text than shown?
    local shown = table.concat(out, ' '):gsub('%s', '')
    local all = tostring(s):gsub('%s', '')
    if #all > #shown then out[#out] = ellipsize(f, out[#out] .. ' \226\128\166', maxw, bold); return out, true end
  end
  return out, false
end

------------------------------------------------------------------ feed parsing

local NAMED = { amp = '&', lt = '<', gt = '>', quot = '"', apos = "'", nbsp = ' ', ensp = ' ', emsp = ' ',
  thinsp = ' ', mdash = '\226\128\148', ndash = '\226\128\147', hellip = '\226\128\166',
  lsquo = '\226\128\152', rsquo = '\226\128\153', ldquo = '\226\128\156', rdquo = '\226\128\157',
  laquo = '\194\171', raquo = '\194\187', copy = '\194\169', reg = '\194\174', trade = '\226\132\162',
  middot = '\194\183', bull = '\226\128\162', euro = '\226\130\172', pound = '\194\163', deg = '\194\176',
  times = '\195\151', shy = '', zwj = '', zwnj = '', eacute = '\195\169', aacute = '\195\161',
  oacute = '\195\179', uacute = '\195\186', iacute = '\195\173', ouml = '\195\182', uuml = '\195\188',
  auml = '\195\164', szlig = '\195\159' }

local function ent(t)
  return (t:gsub('&(#?[%w]+);', function(b)
    if b:sub(1, 1) == '#' then
      local hex = b:sub(2, 2):lower() == 'x'
      local code = hex and tonumber(b:sub(3), 16) or tonumber(b:sub(2))
      if not code or code <= 0 or code > 0x10FFFF or (code >= 0xD800 and code <= 0xDFFF) then return '' end
      if code < 32 and code ~= 10 then return ' ' end
      if code == 0xA0 then return ' ' end
      return utf8.char(code)
    end
    return NAMED[b] or NAMED[b:lower()]
  end))
end

local function attr(tag, name)
  local v = tag:match('%s' .. name .. '%s*=%s*"([^"]*)"') or tag:match('%s' .. name .. "%s*=%s*'([^']*)'")
    or tag:match('%s' .. name .. '%s*=%s*([^%s>"\']+)')
  return v and ent(v) or nil
end

local function element(block, name)
  local _, b = block:find('<' .. name .. '[%s>/]')
  if not b then return nil end
  if block:sub(b, b) ~= '>' then
    local e = block:find('>', b, true)
    if not e then return nil end
    if block:sub(e - 1, e - 1) == '/' then return '' end
    b = e
  end
  local c = block:find('</' .. name .. '%s*>', b + 1)
  if not c then return nil end
  return block:sub(b + 1, c - 1)
end

-- element content as HTML: CDATA literal, the rest entity-decoded once
local function inner(s)
  if not s then return nil end
  local out, pos = {}, 1
  while true do
    local a, b, lit = s:find('<!%[CDATA%[(.-)%]%]>', pos)
    out[#out + 1] = ent(s:sub(pos, (a or #s + 1) - 1))
    if not a then break end
    out[#out + 1] = lit
    pos = b + 1
  end
  return table.concat(out)
end

local DROP = { script = true, style = true, svg = true, iframe = true, noscript = true, head = true, template = true }
local BLOCK = { p = true, div = true, li = true, blockquote = true, pre = true, tr = true, figure = true,
  figcaption = true, section = true, article = true, table = true, ul = true, ol = true, dd = true, dt = true,
  h1 = true, h2 = true, h3 = true, h4 = true, h5 = true, h6 = true, header = true, footer = true }

-- HTML -> text: paragraphs split by a blank line, list items as "• "
local function html_text(html, max)
  local src = tostring(html or ''):gsub('<!%-%-.-%-%->', ' ')
  local out, i, n, skip = {}, 1, #src, nil
  while i <= n do
    local a = src:find('<', i, true)
    if not a then
      if not skip then out[#out + 1] = (src:sub(i):gsub('[\r\n\t]', ' ')) end
      break
    end
    if not skip and a > i then out[#out + 1] = (src:sub(i, a - 1):gsub('[\r\n\t]', ' ')) end
    local b = src:find('>', a, true)
    if not b then break end
    local tag = src:sub(a + 1, b - 1)
    local close, name = tag:match('^(/?)%s*([%a][%w]*)')
    name = name and name:lower()
    if skip then
      if close == '/' and name == skip then skip = nil end
    elseif name then
      if close == '' and DROP[name] and not tag:match('/%s*$') then skip = name
      elseif name == 'br' then out[#out + 1] = '\n'
      elseif close == '' and name == 'li' then out[#out + 1] = '\n\226\128\162 '
      elseif close == '' and name == 'img' then
        local t = attr(' ' .. tag:sub(4), 'title')
        if t and t:match('%S') then out[#out + 1] = '\n\n' .. t:gsub('[\r\n\t]', ' ') .. '\n\n' end
      elseif BLOCK[name] then out[#out + 1] = '\n\n' end
    end
    i = b + 1
  end
  local t = ent(table.concat(out))
  t = t:gsub('\194\160', ' '):gsub('[ \t]+', ' '):gsub(' *\n *', '\n')
  t = t:gsub('\n\226\128\162 *\n', '\n'):gsub('\n\n\n+', '\n\n'):gsub('^%s+', ''):gsub('%s+$', '')
  if max and #t > max then
    t = t:sub(1, max):gsub('[\192-\255][\128-\191]*$', ''):gsub('[\192-\255]$', '')
    local sp = t:match('^.*() ')
    if sp and sp > max * 0.8 then t = t:sub(1, sp - 1) end
    t = t .. '\226\128\166'
  end
  return clean(t)
end

local function one_line(s, max)
  local t = (s or ''):gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', '')
  if max and #t > max then
    t = t:sub(1, max):gsub('[\192-\255][\128-\191]*$', ''):gsub('[\192-\255]$', '')
    local sp = t:match('^.*() ')
    if sp and sp > max * 0.7 then t = t:sub(1, sp - 1) end
    t = t .. '\226\128\166'
  end
  return t
end

local function plain(s) local h = inner(s); if not h then return nil end; return clean(one_line(ent((h:gsub('<[^>]*>', ' '))))) end

local ZONES = { ut = 0, utc = 0, gmt = 0, z = 0, est = -300, edt = -240, cst = -360, cdt = -300, mst = -420,
  mdt = -360, pst = -480, pdt = -420, cet = 60, cest = 120, bst = 60 }
local MONTHS = { jan = 1, feb = 2, mar = 3, apr = 4, may = 5, jun = 6, jul = 7, aug = 8, sep = 9, oct = 10, nov = 11, dec = 12 }
local function zone(z)
  if not z or z == '' then return 0 end
  local sign, hh, mm = z:match('^([%+%-])(%d%d):?(%d%d)$')
  if sign then local m = tonumber(hh) * 60 + tonumber(mm); return sign == '-' and -m or m end
  return ZONES[z:lower()] or 0
end
local function parse_date(s)
  if type(s) ~= 'string' then return nil end
  s = s:gsub('^%s+', ''):gsub('%s+$', '')
  local d, mon, y, hh, mi, ss, z = s:match('(%d%d?)%s+(%a%a%a)%a*%.?%s+(%d%d%d?%d?)%s+(%d%d?):(%d%d):?(%d*)%s*([%+%-]?%w*:?%w*)')
  if d then
    local m = MONTHS[mon:lower()]
    if not m then return nil end
    y = tonumber(y); if y < 100 then y = y + 2000 end
    return days_from(y, m, tonumber(d)) * 86400 + tonumber(hh) * 3600 + tonumber(mi) * 60 + (tonumber(ss) or 0) - zone(z) * 60
  end
  local yy, mm, dd, rest = s:match('^(%d%d%d%d)%-(%d%d)%-(%d%d)(.*)$')
  if yy then
    local h2, m2, s2 = rest:match('^[Tt ](%d%d):(%d%d):?(%d*)')
    local zz = rest:match('([Zz])$') or rest:match('([%+%-]%d%d:?%d%d)$')
    return days_from(tonumber(yy), tonumber(mm), tonumber(dd)) * 86400 + (tonumber(h2) or 0) * 3600
      + (tonumber(m2) or 0) * 60 + (tonumber(s2) or 0) - zone(zz) * 60
  end
  return nil
end

local function absolute(src, base)
  src = tostring(src or ''):gsub('^%s+', ''):gsub('%s+$', '')
  if src == '' or src:match('^data:') then return nil end
  if src:match('^https?://') then return src end
  if src:sub(1, 2) == '//' then return 'https:' .. src end
  local origin = tostring(base or ''):match('^(https?://[^/]+)')
  if not origin then return nil end
  if src:sub(1, 1) == '/' then return origin .. src end
  return (tostring(base):match('^(https?://.*/)') or (origin .. '/')) .. src
end

local function is_pic(u, ty)
  ty = (ty or ''):lower()
  if ty:match('^image') then return true end
  local l = (u or ''):lower():gsub('[?#].*$', '')
  return l:match('%.jpe?g$') or l:match('%.png$') or l:match('%.gif$') or l:match('%.webp$')
end

-- the item's picture: media:content / media:thumbnail / enclosure, else the first real <img>
local function find_img(block, htmls, base)
  for tag in block:gmatch('<media:content%s[^>]*>') do
    local u = attr(tag, 'url')
    if u and (is_pic(u, attr(tag, 'type')) or attr(tag, 'medium') == 'image') then return absolute(u, base) end
  end
  for tag in block:gmatch('<media:thumbnail%s[^>]*>') do
    local u = attr(tag, 'url'); if u then return absolute(u, base) end
  end
  for tag in block:gmatch('<enclosure%s[^>]*>') do
    local u = attr(tag, 'url'); if u and is_pic(u, attr(tag, 'type')) then return absolute(u, base) end
  end
  for _, h in ipairs(htmls) do
    for tag in (h or ''):gmatch('<[Ii][Mm][Gg]%s[^>]*>') do
      local u = attr(tag, 'src')
      local w, hh = tonumber(attr(tag, 'width') or ''), tonumber(attr(tag, 'height') or '')
      local tiny = (w and w <= 80) or (hh and hh <= 80)
      if u and not tiny and not u:match('^data:') and not u:lower():match('feedburner') and not u:lower():match('pixel') then
        return absolute(u, base)
      end
    end
  end
  return nil
end

local function latin1_to_utf8(s)
  return (s:gsub('[\128-\255]', function(c) return utf8.char(c:byte()) end))
end

-- -> { title, items = { {gid, t, l, d, s, body, im} } } or nil, why
local function parse_feed(body)
  if type(body) ~= 'string' then return nil, 'empty answer' end
  local head = body:sub(1, 2048)
  if not (head:find('<rss[%s>]') or head:find('<feed[%s>]') or head:find('<rdf:RDF[%s>]') or head:find('<channel[%s>]')) then
    return nil, 'not a feed'
  end
  local enc = (head:match('<%?xml[^>]-encoding%s*=%s*["\']([^"\']+)') or ''):lower()
  if enc:match('8859') or enc:match('1252') or enc:match('latin') then body = latin1_to_utf8(body) end
  local atom = head:find('<feed[%s>]') ~= nil
  local open, close = atom and '<entry[%s>]' or '<item[%s>]', atom and '</entry>' or '</item>'
  local first = body:find(open) or #body + 1
  local fh = body:sub(1, first - 1)
  local feed = { title = plain(element(fh, 'title')) or '', items = {} }
  local base
  if atom then
    for tag in fh:gmatch('<link%s[^>]*>') do
      local rel = attr(tag, 'rel'); if not rel or rel == 'alternate' then base = attr(tag, 'href'); break end
    end
  else
    base = plain(element(fh, 'link'))
  end
  local pos = 1
  while #feed.items < 100 do
    local a = body:find(open, pos)
    if not a then break end
    local b = body:find(close, a, true)
    if not b then break end
    local blk = body:sub(a, b - 1)
    pos = b + #close
    local it = { t = plain(element(blk, 'title')) or '' }
    local summary, content, gid, date
    if atom then
      for tag in blk:gmatch('<link%s[^>]*>') do
        local rel = attr(tag, 'rel')
        if not rel or rel == 'alternate' then it.l = attr(tag, 'href'); break end
      end
      gid = plain(element(blk, 'id'))
      date = plain(element(blk, 'published')) or plain(element(blk, 'updated'))
      summary, content = inner(element(blk, 'summary')), inner(element(blk, 'content'))
    else
      it.l = plain(element(blk, 'link'))
      gid = plain(element(blk, 'guid'))
      if (not it.l or it.l == '') and gid and gid:match('^https?://') then it.l = gid end
      date = plain(element(blk, 'pubDate')) or plain(element(blk, 'dc:date'))
      summary, content = inner(element(blk, 'description')), inner(element(blk, 'content:encoded'))
    end
    it.l = it.l and (absolute(it.l, base) or it.l) or ''
    it.d = parse_date(date)
    it.im = find_img(blk, { content or '', summary or '' }, it.l ~= '' and it.l or base)
    local stext = summary and html_text(summary, 1200) or ''
    local btext = content and html_text(content, 12000) or stext
    it.s = one_line(stext ~= '' and stext or btext, 360)
    it.body = btext
    if it.t == '' then it.t = one_line(it.s, 80) end
    it.gid = (gid and gid ~= '') and gid or (it.l ~= '' and it.l) or it.t
    if it.gid ~= '' then feed.items[#feed.items + 1] = it end
  end
  return feed
end

------------------------------------------------------------------ data

local cfg                 -- settings.json
local flags               -- flags.json { read = {}, fav = {}, pin = {} }
local saved               -- saved.json { [id] = item }
local caches = {}         -- [sid] = { at, err, items }
local items = {}          -- every item, newest first
local by_id = {}
local view = {}           -- items after the filter
local pages = {}          -- { { items..., big = bool } }
local wrapc = {}          -- [id] = wrapped lines
local st                  -- ctx.state: flt, page, last

local function src_by_id(sid) for _, s in ipairs(cfg.sources) do if s.id == sid then return s end end end

local function default_cfg()
  local c = { sources = {}, refresh = 60, lock_cats = { news = true, comics = false, weather = true, custom = false },
    lock_every = 15, cache_n = 20, pin_n = 50, images = true, screen = 'portrait', order = 'mix', font = 'system',
    offline = 'all', refresh_chg = 0, retry = 60, retry_chg = true, times = {}, controls = 'auto', key_order = 'back-ok-nav',
    clock = { style = 'segments', size = 'L', date_size = 'large', date_bold = false, effect = 'solid',
      pos = 'center', date_pos = 'below', date_font = 'clock' },
    weather = { on = false, unit = 'C', view = 'text', hours = 24, gpos = 'above' } }
  for _, k in ipairs(DEFAULT_SOURCES) do
    local s = SUGGEST[k]
    c.sources[#c.sources + 1] = { id = hash(s.url), url = s.url, title = s.title, cat = s.cat }
  end
  return c
end

-- saved sources whose address moved: true when one was changed
function PIC.seed_sources(c)
  -- Reddit feeds (added by hand or by an older version) go through Open RSS
  local moved = false
  for _, s in ipairs(c.sources) do
    local sub = type(s.url) == 'string' and s.url:match('^https?://[%w%.]*reddit%.com/r/([%w_]+)/?%.rss')
    -- GoComics strips from the dead comicsrss.com feeds go to ComicCaster
    local strip = type(s.url) == 'string' and s.url:match('^https?://www%.comicsrss%.com/rss/([%w%-_]+)%.rss$')
    if sub or strip then
      s.url = sub and ('https://openrss.org/feed/www.reddit.com/r/' .. sub) or ('https://comiccaster.xyz/rss/' .. strip)
      s.id, s.err = hash(s.url), nil
      moved = true
    end
  end
  return moved
end

local function save_cfg() jsave('settings.json', cfg) end
local function save_flags() jsave('flags.json', flags) end
local function save_saved() jsave('saved.json', saved) end

local function snippets_for_lock()
  local out = {}
  for _, it in ipairs(items) do
    local s = src_by_id(it.sid)
    local cat = s and s.cat or 'custom'
    if cfg.lock_cats[cat] then
      out[#out + 1] = { t = it.t, s = it.s, src = s and s.title or '', cat = CAT_LABEL[cat] or cat, d = it.d or 0 }
      if #out >= 30 then break end
    end
  end
  local w = cfg.weather
  jsave('lock.json', { every = cfg.lock_every, items = out, clock = cfg.clock,
    weather = { on = w.on == true, name = w.name, lat = w.lat, lon = w.lon, unit = w.unit, view = w.view, hours = w.hours,
      gpos = w.gpos } })
end

local function rebuild()
  extend()
  items, by_id = {}, {}
  for _, s in ipairs(cfg.sources) do
    local c = caches[s.id]
    if c and c.items then
      for _, it in ipairs(c.items) do
        if not by_id[it.id] then it.sid = s.id; items[#items + 1] = it; by_id[it.id] = it end
      end
    end
  end
  for id, it in pairs(saved) do
    if not by_id[id] then items[#items + 1] = it; by_id[id] = it end
  end
  table.sort(items, function(a, b)
    if (a.d or 0) ~= (b.d or 0) then return (a.d or 0) > (b.d or 0) end
    return a.id < b.id
  end)
end

local function load_all()
  cfg = jload('settings.json') or default_cfg()
  local d = default_cfg()
  for k, v in pairs(d) do if cfg[k] == nil then cfg[k] = v end end
  for _, sub in ipairs({ 'clock', 'weather' }) do
    if type(cfg[sub]) ~= 'table' then cfg[sub] = d[sub] end
    for k, v in pairs(d[sub]) do if cfg[sub][k] == nil then cfg[sub][k] = v end end
  end
  for _, c in ipairs(CATS) do if cfg.lock_cats[c] == nil then cfg.lock_cats[c] = false end end
  if PIC.seed_sources(cfg) then save_cfg(); st.last = 0 end   -- moved sources: fetch on this start
  flags = jload('flags.json') or {}
  flags.read, flags.fav, flags.pin, flags.arch = flags.read or {}, flags.fav or {}, flags.pin or {}, flags.arch or {}
  saved = jload('saved.json') or {}
  for _, s in ipairs(cfg.sources) do caches[s.id] = jload('f-' .. s.id .. '.json') end
  rebuild()
end

local function body_of(it)
  local b = it.hb and sread('b-' .. it.id .. '.txt')
  return b or it.s or ''
end

------------------------------------------------------------------ filter and pages

local function local_day(t) return (t + offset_min() * 60) // 86400 end

local function passes(it, f)
  local s = src_by_id(it.sid)
  if f.cat ~= 'all' and (s and s.cat or 'custom') ~= f.cat then return false end
  if f.src ~= 'all' and it.sid ~= f.src then return false end
  if f.date ~= 'any' then
    local d = it.d or 0
    if f.date == 'today' and local_day(d) ~= local_day(now()) then return false end
    if f.date == '24h' and now() - d > 86400 then return false end
    if f.date == 'week' and now() - d > 7 * 86400 then return false end
  end
  if f.read == 'unread' and flags.read[it.id] then return false end
  if f.read == 'read' and not flags.read[it.id] then return false end
  if f.fav and not flags.fav[it.id] then return false end
  if f.pin and not flags.pin[it.id] then return false end
  -- archived items show only in the "Archived" view
  if (f.arch == true) ~= (flags.arch[it.id] ~= nil) then return false end
  return true
end

local function filter_active(f)
  return f.cat ~= 'all' or f.src ~= 'all' or f.date ~= 'any' or f.read ~= 'all' or f.arch == true
end

local PAD, TITLE_LINES, SUM_LINES, GAP = 12, 3, 5, 10
local ICONS_W = 88

-- comics (sources in the Comics category) show only their picture: no summary, no article text
function PIC.is_comic(it)
  local s = it and src_by_id(it.sid)
  return s ~= nil and s.cat == 'comics'
end

local function card_wrap(it)
  local c = wrapc[it.id]
  if c then return c end
  c = {}
  c.title = wrap(it.t, FM, CW - 2 * PAD - ICONS_W, true, TITLE_LINES)
  c.sum = wrap(it.s or '', FS, CW - 2 * PAD, false, 14)
  if (#c.sum == 1 and c.sum[1] == '') or PIC.is_comic(it) then c.sum = {} end
  wrapc[it.id] = c
  return c
end

PIC.date_h = 22                -- the exact-date line at the bottom of a card

local function short_h(it)
  local c = card_wrap(it)
  return PAD + #c.title * 24 + 4 + 20 + 6 + math.min(SUM_LINES, #c.sum) * 20 + PIC.date_h + PAD
end

-- a picture: from the feed, or for a comic without one, from its page (PIC.page_img)
local function has_pic(it)
  if not cfg.images then return false end
  if it.im and it.im ~= '' then return true end
  return PIC.is_comic(it) and it.l ~= nil and it.l:match('^https?://') ~= nil and not it.noim
end

-- "Sun 29 Nov 2026, 14:05" in local time
function PIC.full_date(t)
  t = tonumber(t)
  if not t or t <= 0 then return '' end
  local days = (t + offset_min() * 60) // 86400
  local y, m, d = civil(days)
  local wd = ({ 'Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat' })[(days + 4) % 7 + 1]
  return string.format('%s %d %s %d, %s', wd, d, MON[m], y, hhmm(t))
end

-- a source's weight: how many of its items are favourites
function PIC.src_weights()
  local w = {}
  for id in pairs(flags.fav) do
    local it = by_id[id] or saved[id]
    if it and it.sid then w[it.sid] = (w[it.sid] or 0) + 1 end
  end
  return w
end

PIC.ORDERS = { { 'mix', 'Mix' }, { 'random', 'Random' }, { 'categorize', 'By source' }, { 'timeline', 'Timeline' } }
PIC.ORDER_SUB = { mix = 'sources take turns, favourite sources first', random = 'sources take turns in random order',
  categorize = 'grouped by category and source', timeline = 'newest first' }

-- the filtered items (newest first) in cfg.order:
--   timeline    as they are
--   categorize  one block per source: by category, then the most favoured source, then the newest
--   mix         sources take turns (one item each per round) so a source never follows itself while
--               others have items left; each round starts with the most favoured sources
--   random      the same turns, the sources shuffled per round (stable until the next refresh)
function PIC.order(list)
  local mode = cfg.order or 'mix'
  if mode == 'timeline' or #list < 3 then return list end
  local w = PIC.src_weights()
  local groups, keys, first = {}, {}, {}
  for k, it in ipairs(list) do
    local sid = it.sid or '?'
    if not groups[sid] then groups[sid] = {}; keys[#keys + 1] = sid; first[sid] = k end
    local gr = groups[sid]
    gr[#gr + 1] = it
  end
  local catpos = {}
  for k, c in ipairs(CATS) do catpos[c] = k end
  local function by_weight(a, b)
    if (w[a] or 0) ~= (w[b] or 0) then return (w[a] or 0) > (w[b] or 0) end
    return first[a] < first[b]
  end
  local out = {}
  if mode == 'categorize' then
    local function cat(sid) local s = src_by_id(sid); return catpos[s and s.cat or 'custom'] or 99 end
    table.sort(keys, function(a, b)
      if cat(a) ~= cat(b) then return cat(a) < cat(b) end
      return by_weight(a, b)
    end)
    for _, sid in ipairs(keys) do for _, it in ipairs(groups[sid]) do out[#out + 1] = it end end
    return out
  end
  local seed = tostring(st.seed or 0)
  local last
  for r = 1, #list do
    local round = {}
    for _, sid in ipairs(keys) do if groups[sid][r] then round[#round + 1] = sid end end
    if #round == 0 then break end
    if mode == 'random' then
      local rk = {}
      for _, sid in ipairs(round) do rk[sid] = hash(seed .. '/' .. r .. '/' .. sid) end
      table.sort(round, function(a, b) return rk[a] < rk[b] end)
    else
      table.sort(round, by_weight)
    end
    -- the previous round's last source does not open this one
    if #round > 1 and round[1] == last then round[1], round[2] = round[2], round[1] end
    for _, sid in ipairs(round) do out[#out + 1] = groups[sid][r] end
    last = round[#round]
  end
  return out
end

local function paginate()
  extend()
  view = {}
  for _, it in ipairs(items) do if passes(it, st.flt) then view[#view + 1] = it end end
  view = PIC.order(view)
  pages = {}
  local page, used = {}, 0
  local function flush() if #page > 0 then pages[#pages + 1] = page end; page, used = {}, 0 end
  for _, it in ipairs(view) do
    if has_pic(it) then
      flush(); page = { it, big = true }; flush()
    else
      local h = short_h(it)
      if #page >= 3 or (#page > 0 and used + GAP + h > CH) then flush() end
      page[#page + 1] = it
      used = used + (#page > 1 and GAP or 0) + h
    end
  end
  flush()
  if st.page > #pages then st.page = math.max(1, #pages) end
  if st.page < 1 then st.page = 1 end
end

------------------------------------------------------------------ network

local queue, busy = {}, false
local pump

-- range: optional "bytes=a-b" (only the start of a file); front: ahead of the queue (what is on
-- screen goes before the pictures saved for offline). Without front, a request made while a
-- screen is drawn (PIC.front) goes ahead too.
local function net_get(url, cb, range, front, tag)
  local j = { url = url, cb = cb, range = range, tag = tag }
  if front or (front == nil and PIC.front) then table.insert(queue, 1, j) else queue[#queue + 1] = j end
  pump()
end

-- a queued download (tagged with its file name) that is now wanted on screen goes first
function PIC.bump(tag)
  for k = 2, #queue do
    if queue[k].tag == tag then table.insert(queue, 1, table.remove(queue, k)); return end
  end
end

pump = function()
  if busy or #queue == 0 then return end
  -- Open RSS answers 429 to back-to-back requests: leave 4 s between two of them
  local host = tostring(queue[1].url):match('^https?://([^/]+)')
  if host == 'openrss.org' and PIC.prev_host == host and not queue[1].spaced then
    queue[1].spaced = true
    busy = true
    pcall(function() ctx:after(4000, function() busy = false; pump() end) end)
    return
  end
  PIC.prev_host = host
  local j = table.remove(queue, 1)
  busy = true
  pcall(function() ctx.net:keep_wifi(300000) end)
  local hdr = { ['User-Agent'] = UA, ['Accept'] = 'application/rss+xml, application/atom+xml, application/xml, text/xml, */*' }
  if j.range then hdr['Range'] = j.range end
  local ok, job, err = pcall(function()
    return ctx.net:request({ url = j.url, method = 'GET', timeout_ms = 30000, headers = hdr },
      function(c, res)
        busy = false
        local okc, e = pcall(j.cb, res)
        if not okc then log('net callback: ' .. tostring(e)) end
        pcall(function() ctx:after(30, pump) end)
        refresh()
      end)
  end)
  if not ok or not job then
    busy = false
    pcall(j.cb, { ok = false, err = tostring(ok and err or job) })
    pcall(function() ctx:after(30, pump) end)
  end
end

local function bad(res)
  if type(res) ~= 'table' then return 'no answer' end
  if res.ok == false then return tostring(res.err or 'no network') end
  local code = tonumber(res.status) or 0
  if code >= 400 or code == 0 then return 'HTTP ' .. code end
  return nil
end

local refreshing = nil       -- { done, total }
local refresh_timer
local schedule_refresh

-- remove article texts and pictures nobody refers to; trim read marks
local function prune()
  extend()
  local keep = {}
  for _, it in ipairs(items) do keep[it.id] = true end
  local ok, list = pcall(function() return ctx.storage:list() end)
  if ok and type(list) == 'table' then
    for _, e in ipairs(list) do
      local name = type(e) == 'table' and e.name or e
      local id = type(name) == 'string' and (name:match('^b%-(%x+)%.txt$') or name:match('^i%-(%x+)%.jpg$')
        or name:match('^i%-(%x+)%-[whsm]%d*%.jpg$'))
      if id and not keep[id] then sremove(name) end
    end
  end
  for id in pairs(flags.read) do if not keep[id] then flags.read[id] = nil end end
  for id in pairs(flags.arch) do if not keep[id] then flags.arch[id] = nil end end
  save_flags()
  PIC.make_room()           -- under the file quota, with room left for weather.json and the rest
end

local function store_feed(s, feed)
  extend()
  local old = caches[s.id] and caches[s.id].items or {}
  local oldby = {}
  for _, it in ipairs(old) do oldby[it.id] = it end
  local t = now()
  local merged, seen = {}, {}
  for _, p in ipairs(feed.items) do
    local id = hash(s.id .. p.gid)
    if not seen[id] then
      seen[id] = true
      local o = oldby[id]
      -- a picture found on the item's page earlier (PIC.page_img) is kept when the feed has none
      local it = { id = id, sid = s.id, t = p.t, l = p.l, s = p.s, im = p.im or (o and o.im), noim = (not p.im) and o and o.noim or nil,
        d = p.d or (o and o.d) or t }
      if o and it.im == o.im then it.ow, it.oh = o.ow, o.oh end    -- the original's size, once read
      if p.body and p.body ~= '' and #p.body > #(p.s or '') + 20 then
        it.hb = true
        if not o or not o.hb or o.s ~= p.s then swrite('b-' .. id .. '.txt', p.body) end
      end
      merged[#merged + 1] = it
    end
  end
  for _, it in ipairs(old) do if not seen[it.id] then seen[it.id] = true; merged[#merged + 1] = it end end
  table.sort(merged, function(a, b) return (a.d or 0) > (b.d or 0) end)
  while #merged > cfg.cache_n do table.remove(merged) end
  caches[s.id] = { at = t, items = merged }
  jsave('f-' .. s.id .. '.json', caches[s.id])
  if (not s.title or s.title == '' or s.auto) and feed.title ~= '' then s.title = one_line(feed.title, 40); s.auto = nil; save_cfg() end
end

local function finish_refresh()
  -- not one source answered (no known Wi-Fi nearby, no internet): the refresh is missed, not done;
  -- PIC.due() then plans the retry
  local missed = refreshing.ok == 0 and refreshing.total > 0
  refreshing = nil
  if missed then
    st.missed = now()
  else
    st.last, st.missed = now(), nil
    st.seed = now()          -- "Random" order: a new shuffle with every refresh
  end
  rebuild(); wrapc = {}; paginate(); prune(); snippets_for_lock()
  schedule_refresh()
  refresh()
  PIC.fetch_new()             -- feeds ticked in the catalog while this refresh ran
  if not missed then PIC.prefetch() end   -- pictures for offline reading (cfg.offline)
end

local function refresh_sources(list)
  if refreshing or #list == 0 then return end
  refreshing = { done = 0, total = #list, ok = 0 }
  for _, s in ipairs(list) do PIC.tried[s.id] = true end
  local function fetch(s, tries)
    net_get(s.url, function(res)
      local why = bad(res)
      local feed, e
      if not why then extend(); feed, e = parse_feed(res.body); if not feed then why = e end end
      -- one more try, 15 s later, after a rate limit (429) or an empty feed (Open RSS answers its first
      -- request for a subreddit with an empty feed while it builds the copy)
      local again = (type(res) == 'table' and tonumber(res.status) == 429) or (feed and #feed.items == 0)
      if again and tries < 2 then
        local ok = pcall(function() ctx:after(15000, function() fetch(s, tries + 1) end) end)
        if ok then return end
      end
      if feed then store_feed(s, feed); s.err = nil; refreshing.ok = refreshing.ok + 1 end
      if why then s.err = why; log(s.url .. ': ' .. why) end
      refreshing.done = refreshing.done + 1
      if refreshing.done >= refreshing.total then finish_refresh() end
    end)
  end
  for _, s in ipairs(list) do fetch(s, 1) end
  refresh()
end
local function urlenc(s)
  return (tostring(s):gsub('[^A-Za-z0-9%-%._~]', function(c) return string.format('%%%02X', c:byte()) end))
end

-- weather for the lock screen (Open-Meteo, no key): saved as weather.json, which lockscreen.lua
-- also updates on its own while the reader is locked
local function weather_url(w)
  local u = string.format('https://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f', w.lat, w.lon)
    .. '&current=temperature_2m,weather_code,wind_speed_10m&hourly=temperature_2m,precipitation,snowfall'
    .. '&daily=temperature_2m_max,temperature_2m_min,sunrise,sunset&timezone=auto&timeformat=unixtime&forecast_days=3'
  if w.unit == 'F' then u = u .. '&temperature_unit=fahrenheit&wind_speed_unit=mph' end
  return u
end

local function fetch_weather(done)
  local w = cfg.weather
  if not (w.on and tonumber(w.lat) and tonumber(w.lon)) then if done then done() end; return end
  net_get(weather_url(w), function(res)          -- ahead of the queue: not behind every feed and picture
    local d = (not bad(res)) and jdec(res.body)
    if type(d) == 'table' and type(d.current) == 'table' then
      -- the same record as lockscreen.lua's fetch_weather (hs, ht, hp, hn, sr, ss: the meteogram)
      local daily = type(d.daily) == 'table' and d.daily or {}
      local hourly = type(d.hourly) == 'table' and d.hourly or {}
      local function first(a) return type(a) == 'table' and tonumber(a[1]) or nil end
      local function nums(a, n)
        local o = {}
        if type(a) == 'table' then for k = 1, math.min(#a, n) do o[k] = tonumber(a[k]) or 0 end end
        return o
      end
      PIC.weather_err = nil
      local saved_ok = jsave('weather.json', { place = w.name, t = tonumber(d.current.temperature_2m), code = tonumber(d.current.weather_code),
        wind = tonumber(d.current.wind_speed_10m), hi = first(daily.temperature_2m_max), lo = first(daily.temperature_2m_min),
        unit = w.unit, at = now(), hs = first(hourly.time), ht = nums(hourly.temperature_2m, 80),
        hp = nums(hourly.precipitation, 80), hn = nums(hourly.snowfall, 80), sr = nums(daily.sunrise, 8), ss = nums(daily.sunset, 8) })
      if not saved_ok then PIC.weather_err = 'could not be saved (storage full)' end
    else
      log('weather: ' .. tostring(bad(res) or 'bad answer'))
      PIC.weather_err = tostring(bad(res) or 'bad answer')
    end
    if done then done() end
  end, nil, true)
end

local function refresh_all() fetch_weather(); refresh_sources(cfg.sources) end

-- the menu's "Refresh weather": only the forecast, not the feeds
function PIC.weather_set() local w = cfg.weather; return w.on and tonumber(w.lat) and tonumber(w.lon) and true or false end
function PIC.refresh_weather()
  if not PIC.weather_set() then toast('Weather: choose a place in Settings'); return end
  PIC.weather_err = nil
  toast('Refreshing the weather\226\128\166')
  fetch_weather(function()
    toast(PIC.weather_err and ('Weather: ' .. PIC.weather_err) or 'Weather updated')
    refresh()
  end)
end

-- the weather on its own when the saved forecast is missing, old (25 min, as lockscreen.lua), for
-- another place or unit, or has no hours for the meteogram: the feeds may not be due for hours
function PIC.weather_due()
  local w = cfg.weather
  if not (w.on and tonumber(w.lat) and tonumber(w.lon)) then return false end
  local wj = jload('weather.json')
  return not (type(wj) == 'table' and wj.place == w.name and wj.unit == w.unit and now() - (tonumber(wj.at) or 0) < 1500
    and (w.view ~= 'graph' or tonumber(wj.hs) ~= nil))
end

-- Automatic refreshes: every cfg.refresh minutes on battery, every cfg.refresh_chg minutes on a
-- charger (0 = as on battery); 0 = by hand only. A missed refresh (st.missed) is tried again
-- after cfg.retry minutes (0 = not before the next regular one), and with cfg.retry_chg as soon
-- as a charger is connected. While the app is open the charger is looked at once a minute.
PIC.CHG_OPTS = { 0, 5, 10, 15, 30, 60, 180 }
PIC.RETRY_OPTS = { 0, 15, 30, 60, 180, 360, 720 }

function PIC.charging()
  local ok, b = pcall(function() return ctx.device:battery() end)
  return ok and type(b) == 'table' and b.charging == true
end

function PIC.interval()
  if PIC.charging() and (cfg.refresh_chg or 0) > 0 then return cfg.refresh_chg end
  return cfg.refresh or 0
end

-- the first of the set times of day (cfg.times: minutes after local midnight) after epoch t
function PIC.next_set_time(t)
  local off = offset_min() * 60
  local day = (t + off) // 86400
  local best
  for _, m in ipairs(cfg.times or {}) do
    local c = day * 86400 + m * 60 - off
    if c <= t then c = c + 86400 end
    if not best or c < best then best = c end
  end
  return best
end

-- when the next automatic refresh is due (epoch seconds), nil when refreshes are by hand only:
-- the interval (or the retry of a missed refresh), or a set time of day, whichever comes first
function PIC.due()
  local iv = PIC.interval()
  local due
  local retry = cfg.retry or 0
  if st.missed and retry > 0 then
    due = st.missed + (iv > 0 and math.min(retry, iv) or retry) * 60   -- also for a missed set time
  elseif iv > 0 then
    due = (st.missed or st.last or 0) + iv * 60
  end
  -- a set time after the last attempt; the very first start counts from now
  local since = math.max(st.last or 0, st.missed or 0)
  local fixed = PIC.next_set_time(since > 0 and since or now())
  if fixed and (not due or fixed < due) then due = fixed end
  return due
end

-- "3:00", "21:15", "2115", "9.30" -> minutes after midnight
function PIC.parse_time(s)
  local h, m = tostring(s or ''):match('^%s*(%d%d?)[:%.h ]?(%d%d)%s*$')
  h, m = tonumber(h), tonumber(m)
  if h and m and h < 24 and m < 60 then return h * 60 + m end
  return nil
end

schedule_refresh = function()
  pcall(function() if refresh_timer then refresh_timer:cancel() end end)
  refresh_timer = nil
  local due = PIC.due()
  if not due then return end
  local ms = math.max(3, math.min(due - now(), 86400)) * 1000
  local ok, h = pcall(function() return ctx:after(ms, function() refresh_timer = nil; refresh_all() end) end)
  refresh_timer = ok and h or nil
end

-- the charger, once a minute: plugging it in retries a missed refresh (cfg.retry_chg), and both
-- plugging and unplugging switch between the two intervals
function PIC.watch_charger()
  local now_chg = PIC.charging()
  if PIC.was_chg ~= nil and now_chg ~= PIC.was_chg and not refreshing then
    if now_chg and st.missed and cfg.retry_chg then refresh_all() else schedule_refresh() end
  end
  PIC.was_chg = now_chg
  pcall(function() if PIC.chg_timer then PIC.chg_timer:cancel() end end)
  local ok, h = pcall(function() return ctx:after(60000, PIC.watch_charger) end)
  PIC.chg_timer = ok and h or nil
end

-- pictures, fetched for the page on screen
local imgstate = {}          -- [id] = 'loading' | 'ok' | 'fail'
local decoded = {}           -- [id] = image handle
PIC.dim = {}                 -- [id] = { w, h } of the decoded picture (kept after release)

-- The reader's storage takes at most 512 files (ctx.storage:usage().max_files). Pictures and
-- article texts are a cache: they may take all but PIC.FILE_SPARE of them, the rest is kept for
-- settings, feeds, flags, lock.json and the lock screen's weather.json. Over the limit (or when a
-- write failed: force) the oldest items' files go first, full-size copies before card pictures
-- before texts; favourites and pins are kept. A removed picture is downloaded again when shown,
-- a removed text falls back to the feed's summary. True when files were removed.
PIC.FILE_SPARE = 40
function PIC.file_limit()
  local ok, u = pcall(function() return ctx.storage:usage() end)
  local m = ok and type(u) == 'table' and tonumber(u.max_files) or 512
  return m - PIC.FILE_SPARE
end
function PIC.make_room(force)
  local ok, list = pcall(function() return ctx.storage:list() end)
  if not ok or type(list) ~= 'table' then return false end
  local limit = PIC.file_limit()
  if #list <= limit and not force then return false end
  local goal = math.min(#list, limit) - 16       -- some room, so not every new file evicts one
  extend()
  local cand = {}
  for _, e in ipairs(list) do
    local name = type(e) == 'table' and e.name or e
    if type(name) == 'string' then
      local id, rank = name:match('^b%-(%x+)%.txt$'), 3
      if not id then id = name:match('^i%-(%x+)%.jpg$'); rank = 2 end
      if not id then id = name:match('^i%-(%x+)%-[whsm]%d*%.jpg$'); rank = 1 end
      if id and not (flags.fav[id] or flags.pin[id]) then
        local it = by_id[id]
        cand[#cand + 1] = { name = name, id = id, d = it and (it.d or 0) or -1, rank = rank }
      end
    end
  end
  table.sort(cand, function(a, b) if a.d ~= b.d then return a.d < b.d end return a.rank < b.rank end)
  local n, removed = #list, false
  for _, c in ipairs(cand) do
    if n <= goal then break end
    sremove(c.name)
    n, removed = n - 1, true
    if c.rank == 2 then
      imgstate[c.id] = nil
      if decoded[c.id] then pcall(function() decoded[c.id]:release() end); decoded[c.id] = nil end
    elseif c.rank == 1 and PIC.zstate then
      local key = c.id .. '-m'
      PIC.zstate[key] = nil
      if PIC.zdec[key] then pcall(function() PIC.zdec[key]:release() end); PIC.zdec[key] = nil end
    end
  end
  if removed then log('storage: freed ' .. (#list - n) .. ' cached files') end
  return removed
end
-- Pictures come as compressed greyscale JPEGs (the only format the reader decodes; the screen is
-- black and white anyway), made to size by a resizer, by the first route that works:
--   ws    images.weserv.nl from the original: greyscale, quality q
--   wsic  weserv from imagecdn.app's PNG copy, for sites weserv refuses ("Domain or TLD blocked by
--         policy": smbc-comics.com, gocomics.com); still greyscale at quality q
--   ic    imagecdn.app alone (colour, its own quality)
-- A body over 128 KB arrives cut: the same route is asked again 30 % smaller (up to twice).
PIC.ws_refused = {}          -- [host] = true once weserv refused it: start at wsic

function PIC.enc(u)
  return (tostring(u):gsub('[^A-Za-z0-9%-%._~]', function(c) return string.format('%%%02X', c:byte()) end))
end

function PIC.rs_url(route, src, w, h, q, enlarge)
  local fit = '&w=' .. w .. '&h=' .. h .. '&fit=inside&output=jpg&q=' .. q .. '&filt=greyscale' .. (enlarge and '' or '&we')
  if route == 'ws' then return 'https://images.weserv.nl/?url=' .. PIC.enc(src) .. fit end
  local ic = 'https://imagecdn.app/v2/image/' .. PIC.enc(src)
  if route == 'wsic' then return 'https://images.weserv.nl/?url=' .. PIC.enc(ic .. '?format=png') .. fit end
  return ic .. '?width=' .. w .. '&height=' .. h .. '&fit=inside&format=jpg'
end

-- fetch src as a JPEG fitting w x h into storage file `name`; done(true | false)
function PIC.fetch_jpeg(src, w, h, q, name, done)
  local host = tostring(src):match('^https?://([^/]+)')
  local routes = (host and PIC.ws_refused[host]) and { 'wsic', 'ic' } or { 'ws', 'wsic', 'ic' }
  local front = PIC.front == true      -- asked for the screen: its retries stay ahead too
  local function try(ri, scale, tries)
    local rw, rh = math.max(16, math.floor(w * scale)), math.max(16, math.floor(h * scale))
    net_get(PIC.rs_url(routes[ri], src, rw, rh, q, false), function(res)
      local body = type(res) == 'table' and res.body
      local cut = type(res) == 'table' and res.err == 'limit_exceeded'
      if not bad(res) and not cut and type(body) == 'string' and body:sub(1, 3) == '\255\216\255' then
        swrite(name, body); done(true); return
      end
      if cut and tries < 3 then try(ri, scale * 0.7, tries + 1); return end
      if routes[ri] == 'ws' and host and type(res) == 'table' and tonumber(res.status) == 400 then PIC.ws_refused[host] = true end
      if ri < #routes then try(ri + 1, scale, tries) else done(false) end
    end, nil, front, name)
  end
  try(1, 1, 1)
end

-- the comic on a web page: SMBC-style <img id="cc-comic">, else og:image / twitter:image
function PIC.page_img(html, base)
  if type(html) ~= 'string' then return nil end
  local tag = html:match('<img[^>]-id%s*=%s*["\']cc%-comic["\'][^>]*>')
  local u = tag and attr(' ' .. tag:sub(5), 'src')
  if not u then
    for t in html:gmatch('<meta[^>]+>') do
      local p = attr(' ' .. t:sub(6), 'property') or attr(' ' .. t:sub(6), 'name')
      if p == 'og:image' or p == 'twitter:image' then u = attr(' ' .. t:sub(6), 'content'); if u then break end end
    end
  end
  return u and absolute(u, base) or nil
end

-- an item changed after its feed was stored (picture address found on its page): save it
function PIC.save_item(it)
  local c = caches[it.sid]
  if c then jsave('f-' .. it.sid .. '.json', c) end
  local s = saved[it.id]
  if s then s.im, s.noim, s.ow, s.oh = it.im, it.noim, it.ow, it.oh; save_saved() end
end

local function want_img(it)
  if not has_pic(it) then return end
  local name = 'i-' .. it.id .. '.jpg'
  if imgstate[it.id] == 'loading' and PIC.front then PIC.bump(name) end   -- now on screen
  if imgstate[it.id] then return end
  local okx, ex = pcall(function() return ctx.storage:exists(name) end)
  if okx and ex then imgstate[it.id] = 'ok'; return end
  imgstate[it.id] = 'loading'
  local front = PIC.front
  local function fetch(src)
    PIC.fetch_jpeg(src, IMG_W, PIC.req_h, 60, name, function(ok)
      imgstate[it.id] = ok and 'ok' or 'fail'
      if ok and cfg.offline == 'all' then PIC.want_zoom(it) end   -- the full-size copy too
    end)
  end
  if it.im and it.im ~= '' then fetch(it.im); return end
  -- a comic whose feed has no picture: open its page and take the comic from there
  net_get(it.l, function(res)
    local u = (not bad(res)) and PIC.page_img(res.body, it.l) or nil
    if not u then it.noim = true; imgstate[it.id] = 'fail'; PIC.save_item(it); return end
    it.im = u
    PIC.save_item(it)
    local was = PIC.front
    PIC.front = front                    -- keep the page's priority for the picture itself
    fetch(u)
    if front and cfg.offline == 'all' then PIC.want_zoom(it) end
    PIC.front = was
  end, nil, nil, name)
end
local function get_img(it)
  if decoded[it.id] then return decoded[it.id] end
  if imgstate[it.id] ~= 'ok' then return nil end
  local b = sread('i-' .. it.id .. '.jpg')
  if not b then imgstate[it.id] = nil; return nil end
  local ok, im = pcall(function() return ctx.image:decode(b) end)
  if ok and im then
    decoded[it.id] = im
    local iw, ih = tonumber(im.width), tonumber(im.height)
    if iw and ih and iw > 0 and ih > 0 then PIC.dim[it.id] = { iw, ih } end
    return im
  end
  imgstate[it.id] = 'fail'
  return nil
end
-- size of the picture scaled (up or down) to fit inside w x h; the box itself until it is known
function PIC.fit(it, w, h)
  local d = PIC.dim[it.id]
  if not d then return w, math.min(h, IMG_H) end
  local s = math.min(w / d[1], h / d[2])
  return math.max(1, math.floor(d[1] * s)), math.max(1, math.floor(d[2] * s))
end
-- free pictures not wanted on this frame (called at the start of on_draw); keep[id .. '-w'] /
-- keep[id .. '-h'] keep a zoomed picture
local function release_except(keep)
  for id, im in pairs(decoded) do
    if not keep[id] then pcall(function() im:release() end); decoded[id] = nil end
  end
  for key, im in pairs(PIC.zdec) do
    if not keep[key] then pcall(function() im:release() end); PIC.zdec[key] = nil end
  end
end

------------------------------------------------------------------ full-size pictures
-- One full-size copy per picture, i-<id>-m.jpg: greyscale, quality 60 (lower qualities show JPEG
-- noise around line art once dithered), the original's own size up
-- to 2400 px on the long side (never enlarged; smaller again when it would pass the 128 KB download
-- limit). Every zoom is drawn from it on the reader: fit to width / height, the magnifier (its
-- 100 % = 1:1 is this copy's own pixels), in either orientation, so zooming needs no network.
-- It is fetched when a zoom is opened, or with the "Download for offline" setting right after each
-- refresh (PIC.prefetch). The reader cannot draw part of a decoded picture (g:image's src fails on
-- runtime pictures), so a zoom draws the whole picture shifted and covers what lies outside.
PIC.zstate = {}              -- [id .. '-m'] = 'loading' | 'ok' | 'fail'
PIC.zdec = {}                -- [id .. '-m'] = decoded picture
PIC.mdim = {}                -- [id] = { w, h } of the full-size copy (kept after release)
PIC.ZSTEPS = { 0.25, 0.33, 0.5, 0.67, 0.75, 1, 1.25, 1.5, 2, 2.5, 3 }

-- the file suffix of the full-size copy (the same for every zoom; kept as a function for callers)
function PIC.zspec() return 'm' end

function PIC.want_zoom(it)
  local key = it.id .. '-m'
  local name = 'i-' .. key .. '.jpg'
  if PIC.zstate[key] == 'loading' and PIC.front then PIC.bump(name) end   -- now on screen
  if PIC.zstate[key] then return end           -- a failed one is tried again by PIC.prefetch only
  local okx, ex = pcall(function() return ctx.storage:exists(name) end)
  if okx and ex then PIC.zstate[key] = 'ok'; return end
  if not (it.im and it.im ~= '') then return end      -- the picture's address comes with want_img
  PIC.zstate[key] = 'loading'
  PIC.fetch_jpeg(it.im, 2400, 2400, 60, name, function(ok) PIC.zstate[key] = ok and 'ok' or 'fail' end)
end

function PIC.get_zoom(it)
  local key = it.id .. '-m'
  if PIC.zdec[key] then return PIC.zdec[key] end
  if PIC.zstate[key] ~= 'ok' then
    -- downloaded in an earlier session (the state is per session)
    local okx, ex = pcall(function() return ctx.storage:exists('i-' .. key .. '.jpg') end)
    if not (okx and ex) then return nil end
    PIC.zstate[key] = 'ok'
  end
  local b = sread('i-' .. key .. '.jpg')
  if not b then PIC.zstate[key] = nil; return nil end
  extend()
  local ok, im = pcall(function() return ctx.image:decode(b) end)
  if ok and im then
    PIC.zdec[key] = im
    local w, h = tonumber(im.width), tonumber(im.height)
    if w and h and w > 0 and h > 0 then PIC.mdim[it.id] = { w, h } end
    return im
  end
  PIC.zstate[key] = 'fail'
  return nil
end

-- Download for offline (cfg.offline): after a refresh, fetch every item's card picture ('cards'),
-- and its full-size copy too ('all'), newest first, so the day's news and comics work without a
-- network. The header counts down what is left.
PIC.OFFLINE = { { 'off', 'Off' }, { 'cards', 'Card pictures' }, { 'all', 'Card pictures + full size' } }
PIC.OFFLINE_SUB = { off = 'pictures load when they are shown', cards = 'card pictures after each refresh',
  all = 'card pictures and full-size copies after each refresh: zoom works offline' }
function PIC.prefetch()
  if not cfg.images or cfg.offline == 'off' then return end
  extend()
  -- newest first, as far as the file quota goes (PIC.make_room): older ones load when shown
  local okl, list = pcall(function() return ctx.storage:list() end)
  local free = PIC.file_limit() - 16 - ((okl and type(list) == 'table') and #list or 0)
  local function missing(name)
    local okx, ex = pcall(function() return ctx.storage:exists(name) end)
    return not (okx and ex)
  end
  for _, it in ipairs(items) do
    if has_pic(it) then
      free = free - (missing('i-' .. it.id .. '.jpg') and 1 or 0)
        - ((cfg.offline == 'all' and missing('i-' .. it.id .. '-m.jpg')) and 1 or 0)
      if free < 0 then break end
      if imgstate[it.id] == 'fail' then imgstate[it.id] = nil end          -- another try
      if PIC.zstate[it.id .. '-m'] == 'fail' then PIC.zstate[it.id .. '-m'] = nil end
      want_img(it)
      -- (a comic whose picture comes from its page gets its full-size copy once want_img found it)
      if cfg.offline == 'all' then PIC.want_zoom(it) end
    end
  end
  PIC.pf = #queue > 0 or busy
end

------------------------------------------------------------------ marks

local function set_read(it, v) flags.read[it.id] = v and now() or nil; save_flags() end

local function sync_saved(it)
  if flags.fav[it.id] or flags.pin[it.id] then
    saved[it.id] = { id = it.id, sid = it.sid, t = it.t, l = it.l, s = it.s, im = it.im, d = it.d, hb = it.hb }
  else
    saved[it.id] = nil
  end
  save_saved()
end

local function toggle_fav(it)
  flags.fav[it.id] = (not flags.fav[it.id]) and true or nil
  sync_saved(it); save_flags()
  if st.flt.fav then paginate() end
end

local function toggle_pin(it)
  if flags.pin[it.id] then
    flags.pin[it.id] = nil
  else
    flags.pin[it.id] = now()
    -- keep at most pin_n: the oldest pins go
    local list = {}
    for id, t in pairs(flags.pin) do list[#list + 1] = { id = id, t = tonumber(t) or 0 } end
    table.sort(list, function(a, b) return a.t > b.t end)
    for k = cfg.pin_n + 1, #list do
      local id = list[k].id
      flags.pin[id] = nil
      if by_id[id] then sync_saved(by_id[id]) end
    end
  end
  sync_saved(it); save_flags()
  if st.flt.pin then paginate() end
end

------------------------------------------------------------------ ui state

local mode = 'main'          -- main | article | settings | sources | lock | storage | filter
local menu_open = false
local modal = nil            -- { title, rows = { {label, on, checked} }, page }
local qr = nil               -- { img, link }
local art = nil              -- the open article { it, lines, pages, page }
local rows_page = 1
local last_err
local hits = {}

local function hit(x, y, w, h, fn) hits[#hits + 1] = { x, y, w, h, fn } end

local function open_modal(title, rows)
  modal = { title = title, rows = rows, page = 1 }
  -- the buttons' cursor starts on the current choice (the ticked row) when it is on the first page
  PIC.mcur = 1
  for k = 1, math.min(#rows, 9) do if rows[k].checked then PIC.mcur = k; break end end
  refresh()
end
local function close_modal() modal = nil; refresh() end

local function pick(title, options, current, fn)
  local rows = {}
  for _, o in ipairs(options) do
    rows[#rows + 1] = { label = o[2], checked = o[1] == current, on = function() close_modal(); fn(o[1]) end }
  end
  open_modal(title, rows)
end

local function refresh_label(m)
  if m == 0 then return 'Manual' end
  if m < 60 then return m .. ' min' end
  if m < 1440 then return (m // 60) .. ' h' end
  return 'Daily'
end

------------------------------------------------------------------ drawing pieces

local function heart(g, cx, cy, s, filled)
  local pts = {}
  for k = 0, 23 do
    local a = k * math.pi * 2 / 24
    local x = 16 * math.sin(a) ^ 3
    local y = 13 * math.cos(a) - 5 * math.cos(2 * a) - 2 * math.cos(3 * a) - math.cos(4 * a)
    pts[#pts + 1] = math.floor(cx + x * s / 34 + 0.5)
    pts[#pts + 1] = math.floor(cy - y * s / 34 - s * 0.05 + 0.5)
  end
  if filled then g:polygon(pts, { fill = true }) else g:polygon(pts, { line_width = 2 }) end
end

local function pin(g, cx, cy, s, filled)
  local k = s / 24
  local function P(x, y) return math.floor(cx + x * k + 0.5), math.floor(cy + y * k + 0.5) end
  local pts = {}
  for _, p in ipairs({ { -6, -12 }, { 6, -12 }, { 6, -9 }, { 4, -9 }, { 4, -1 }, { 9, 3 }, { -9, 3 }, { -4, -1 }, { -4, -9 }, { -6, -9 } }) do
    local x, y = P(p[1], p[2]); pts[#pts + 1] = x; pts[#pts + 1] = y
  end
  if filled then g:polygon(pts, { fill = true }) else g:polygon(pts, { line_width = 2 }) end
  local x1, y1 = P(0, 3); local x2, y2 = P(0, 13)
  g:line(x1, y1, x2, y2, { line_width = 2 })
end

local function arrow(g, cx, cy, dir, enabled)
  local s = 12
  local pts = dir < 0 and { cx + s // 2, cy - s, cx - s // 2, cy, cx + s // 2, cy + s }
    or { cx - s // 2, cy - s, cx + s // 2, cy, cx - s // 2, cy + s }
  if enabled then g:polygon(pts, { fill = true }) else g:polygon(pts) end
end

-- circular arrow; `busy` draws a dot in the middle while a refresh runs
local function reload_icon(g, cx, cy, busy)
  g:arc(cx, cy, 12, 40, 330, { line_width = 3 })
  local a = math.rad(330)
  local ex, ey = cx + 12 * math.cos(a), cy + 12 * math.sin(a)
  g:polygon({ math.floor(ex + 8), math.floor(ey + 2), math.floor(ex - 7), math.floor(ey + 3), math.floor(ex + 1), math.floor(ey - 10) }, { fill = true })
  if busy then g:circle(cx, cy, 4, { fill = true }) end
end

local function burger(g, x, y)
  for k = 0, 2 do g:rect(x, y + k * 9, 26, 3, { fill = true }) end
end

local function check(g, x, y, on)
  g:rect(x, y, 24, 24, { line_width = 2 })
  if on then g:polyline({ x + 5, y + 12, x + 10, y + 18, x + 19, y + 6 }, { line_width = 3 }) end
end

local function nav_slots(g, plain_bar)
  g:line(0, NAV_Y, W, NAV_Y, { line_width = 2 })
  if plain_bar then return end
  local s = W // 5
  for k = 1, 4 do g:line(k * s, NAV_Y + 10, k * s, H - 10) end
end

-- page scrollbar: opened by a tap on the page number, above the bottom bar. Drag (or tap) on the
-- bar to move; the page follows the finger, lifting it closes the bar.
local SB = { x = 12, y = NAV_Y - 96, w = W - 24, h = 88, tx = 56, tw = W - 112, ty = NAV_Y - 36 }
local scrub = false
local cur_pager = nil           -- the pager drawn last (its page, count, jump)

local function scrub_page(x, p)
  if p.count < 2 then return 1 end
  local f = (x - SB.tx) / SB.tw
  f = math.max(0, math.min(1, f))
  return math.floor(f * (p.count - 1) + 0.5) + 1
end

local function draw_scrub(g, p)
  g:rect(SB.x, SB.y, SB.w, SB.h, { fill = true, color = 0 })
  g:rect(SB.x, SB.y, SB.w, SB.h, { radius = 10, line_width = 2 })
  g:text(W // 2, SB.y + 8, 'Page ' .. p.page .. ' of ' .. p.count, { font = FM, bold = true, align = 'center' })
  g:text(SB.x + 22, SB.ty - 10, '1', { font = FS, align = 'center' })
  g:text(SB.x + SB.w - 22, SB.ty - 10, tostring(p.count), { font = FS, align = 'center' })
  g:rect(SB.tx, SB.ty - 3, SB.tw, 6, { radius = 3 })
  if p.count <= 60 then
    for k = 0, p.count - 1 do
      local x = SB.tx + (p.count > 1 and (k * SB.tw) // (p.count - 1) or 0)
      g:line(x, SB.ty + 6, x, SB.ty + 11)
    end
  end
  local tx = SB.tx + (p.count > 1 and ((p.page - 1) * SB.tw) // (p.count - 1) or 0)
  g:rect(tx - 12, SB.ty - 18, 24, 36, { radius = 6, fill = true })
end

-- screen-turn icon: the other orientation's outline with a curved arrow
function PIC.rotate_icon(g, cx, cy)
  local land = W > H
  local w, h = land and 18 or 30, land and 30 or 18
  g:rect(cx - w // 2 - 4, cy - h // 2 + 2, w, h, { radius = 3, line_width = 2 })
  g:arc(cx + 2, cy, 15, 200, 320, { line_width = 2 })
  local a = math.rad(320)
  local ex, ey = cx + 2 + 15 * math.cos(a), cy + 15 * math.sin(a)
  g:polygon({ math.floor(ex + 6), math.floor(ey + 3), math.floor(ex - 5), math.floor(ey + 3), math.floor(ex + 1), math.floor(ey - 7) }, { fill = true })
end

-- the bottom bar of the list and the article: < | heart (or screen turn) | page | pin | >
-- p = { page, count, go(d), jump(n), fav, pin, on_fav, on_pin, rotate }
local function pager_bar(g, p)
  cur_pager = p
  nav_slots(g)
  local y, s = NAV_Y + 41, W // 5
  local c = s // 2
  arrow(g, c, y, -1, p.page > 1)
  if p.rotate then PIC.rotate_icon(g, s + c, y) else heart(g, s + c, y + 1, 30, p.fav) end
  g:text(W // 2, NAV_Y + 28, (p.count == 0 and 0 or p.page) .. '/' .. p.count, { font = FM, align = 'center', bold = true })
  pin(g, 3 * s + c, y - 3, 30, p.pin)
  arrow(g, 4 * s + c, y, 1, p.page < p.count)
  hit(0, NAV_Y, s, 82, function() p.go(-1) end)
  hit(s, NAV_Y, s, 82, p.on_fav)
  if scrub then g:rect(W // 2 - 42, NAV_Y + 14, 84, 54, { radius = 8, line_width = 2 }) end
  hit(2 * s, NAV_Y, s, 82, function()
    scrub = (not scrub) and p.count > 1
    refresh()
  end)
  hit(3 * s, NAV_Y, s, 82, p.on_pin)
  hit(4 * s, NAV_Y, W - 4 * s, 82, function() p.go(1) end)
  if scrub then
    draw_scrub(g, p)
    -- the panel swallows taps that are not on its bar; the bar itself is handled in on_input
    hit(SB.x, SB.y, SB.w, SB.h, function() end)
  end
end

local function cat_of(it) local s = src_by_id(it.sid); return s and s.cat or 'custom' end
local function src_title(it) local s = src_by_id(it.sid); return s and s.title or 'Saved' end

local function meta_line(it)
  local parts = { CAT_LABEL[cat_of(it)] or '', src_title(it) }
  local a = ago(it.d); if a ~= '' then parts[#parts + 1] = a end
  return table.concat(parts, ' \194\183 ')
end

local function card_icons(g, it, x, y, w)
  local hx, px = x + w - 66, x + w - 26
  if PIC.btn then   -- buttons: Favourite / Pin are in the menu; the card only shows what is set
    if flags.fav[it.id] then heart(g, hx, y + 26, 22, true) end
    if flags.pin[it.id] then pin(g, px, y + 24, 22, true) end
    return
  end
  heart(g, hx, y + 26, 22, flags.fav[it.id])
  pin(g, px, y + 24, 22, flags.pin[it.id])
  hit(hx - 22, y, 44, 50, function() toggle_fav(it); refresh() end)
  hit(px - 20, y, 42, 50, function() toggle_pin(it); refresh() end)
end

local open_article

-- the card selected with the buttons: a second, thick frame inside its border
function PIC.sel_frame(g, it, y, h)
  if PIC.btn and PIC.selid == it.id then g:rect(CX + 3, y + 3, CW - 6, h - 6, { radius = 8, line_width = 4 }) end
end

local function draw_short(g, it, y, h)
  local c = card_wrap(it)
  local unread = not flags.read[it.id]
  g:rect(CX, y, CW, h, { radius = 10, line_width = unread and 2 or 1 })
  PIC.sel_frame(g, it, y, h)
  hit(CX, y, CW, h, function() open_article(it) end)
  local ty = y + PAD
  for _, l in ipairs(c.title) do g:text(CX + PAD, ty, l, { font = FM, bold = unread }); ty = ty + 24 end
  ty = ty + 4
  g:text(CX + PAD, ty, ellipsize(FS, (unread and '\226\128\162 ' or '') .. meta_line(it), CW - 2 * PAD), { font = FS })
  ty = ty + 26
  local n = math.max(0, (y + h - PAD - PIC.date_h - ty) // 20)
  for k = 1, math.min(n, #c.sum) do
    local l = c.sum[k]
    if k == n and #c.sum > n then l = ellipsize(FS, l .. ' \226\128\166', CW - 2 * PAD) end
    g:text(CX + PAD, ty, l, { font = FS }); ty = ty + 20
  end
  PIC.date_line(g, it, y, h)
  card_icons(g, it, CX, y, CW)
end

-- the exact date, bottom right inside the card
function PIC.date_line(g, it, y, h)
  local s = PIC.full_date(it.d)
  if s ~= '' then g:text(CX + CW - PAD, y + h - PAD - 18, s, { font = FS, align = 'right' }) end
end

-- the picture scaled to the full width w (height at most h, so portrait pictures stop at h),
-- top-aligned; the grey JPEG is dithered by g:image after scaling, so an enlarged picture keeps
-- its tones. Returns the height used.
local function draw_picture(g, it, x, y, w, h)
  local im = get_img(it)
  if im then
    local dw, dh = PIC.fit(it, w, h)
    g:image(im, x + (w - dw) // 2, y, { w = dw, h = dh })
    return dh
  end
  g:rect(x, y, w, h, { radius = 6 })
  g:pattern(x + 1, y + 1, w - 2, h - 2, { kind = 'dot', density = 6 })
  local s = imgstate[it.id] == 'fail' and 'Picture not available' or 'Loading picture\226\128\166'
  local tw = mw(FS, s)
  g:rect(x + (w - tw) // 2 - 10, y + h // 2 - 16, tw + 20, 32, { fill = true, color = 0 })
  g:text(x + w // 2, y + h // 2 - 10, s, { font = FS, align = 'center' })
  return h
end

local function draw_big(g, it, y, h)
  local c = card_wrap(it)
  local unread = not flags.read[it.id]
  g:rect(CX, y, CW, h, { radius = 10, line_width = unread and 2 or 1 })
  PIC.sel_frame(g, it, y, h)
  hit(CX, y, CW, h, function() open_article(it) end)
  local ty = y + PAD
  for _, l in ipairs(c.title) do g:text(CX + PAD, ty, l, { font = FM, bold = unread }); ty = ty + 24 end
  ty = ty + 4
  g:text(CX + PAD, ty, ellipsize(FS, (unread and '\226\128\162 ' or '') .. meta_line(it), CW - 2 * PAD), { font = FS })
  ty = ty + 28
  local sum_n = math.min(#c.sum, 6)
  local ph = y + h - PAD - PIC.date_h - ty - sum_n * 20 - 8
  ph = draw_picture(g, it, CX + PAD, ty, CW - 2 * PAD, ph)
  ty = ty + ph + 8
  local n = math.max(0, (y + h - PAD - PIC.date_h - ty) // 20)
  for k = 1, math.min(n, #c.sum) do
    local l = c.sum[k]
    if k == n and #c.sum > n then l = ellipsize(FS, l .. ' \226\128\166', CW - 2 * PAD) end
    g:text(CX + PAD, ty, l, { font = FS }); ty = ty + 20
  end
  PIC.date_line(g, it, y, h)
  card_icons(g, it, CX, y, CW)
end

local function flt_label()
  local f, parts = st.flt, {}
  if f.cat ~= 'all' then parts[#parts + 1] = CAT_LABEL[f.cat] end
  if f.src ~= 'all' then local s = src_by_id(f.src); parts[#parts + 1] = s and s.title or '?' end
  if f.date == 'today' then parts[#parts + 1] = 'today' elseif f.date == '24h' then parts[#parts + 1] = '24 h'
  elseif f.date == 'week' then parts[#parts + 1] = '7 days' end
  if f.read ~= 'all' then parts[#parts + 1] = f.read end
  if f.fav then parts[#parts + 1] = 'favourites' end
  if f.pin then parts[#parts + 1] = 'pinned' end
  if f.arch then parts[#parts + 1] = 'archived' end
  if #parts == 0 then return 'All sources' end
  return table.concat(parts, ' \194\183 ')
end

local function status_line()
  if refreshing then return 'Refreshing ' .. refreshing.done .. '/' .. refreshing.total .. '\226\128\166' end
  -- pictures for offline reading still on their way (each picture is one or more requests)
  if PIC.pf then
    if #queue == 0 and not busy then PIC.pf = nil
    else return 'Saving pictures for offline: ' .. #queue .. ' left\226\128\166' end
  end
  local s = flt_label() .. ' \194\183 ' .. #view .. ' items'
  if st.last and st.last > 0 then s = s .. ' \194\183 ' .. hhmm(st.last) end
  if st.missed then s = s .. ' \194\183 offline' end
  return s
end

local function header(g, title, sub, back, right_w)
  local x = 16
  right_w = right_w or 100
  if back then
    if not PIC.btn then   -- buttons: the Back button does this; no link on screen
      arrow(g, 22, 36, -1, true)
      g:text(36, 23, 'Back', { font = FM })
      hit(0, 0, 120, TOP_H, back)
    end
    -- centred between Back and an equal margin on the right (where Archive / + sit): the large
    -- font if it fits, else the medium one, else shortened with an ellipsis
    local room = W - 2 * 128
    if mw(FL, title, true) <= room then
      g:text(W // 2, 22, title, { font = FL, bold = true, align = 'center' })
    else
      g:text(W // 2, 25, ellipsize(FM, title, room, true), { font = FM, bold = true, align = 'center' })
    end
  else
    g:text(x, 10, title, { font = FL, bold = true })
    if sub then g:text(x, 42, ellipsize(FS, sub, W - x - right_w), { font = FS }) end
  end
  g:line(0, TOP_H, W, TOP_H, { line_width = 2 })
end

------------------------------------------------------------------ screens

local function draw_main(g)
  header(g, 'Ink News', status_line(), nil, PIC.btn and 90 or 216)
  local page = pages[st.page]
  if PIC.btn then
    -- buttons: a card is selected (OK opens it); the page number replaces the touch buttons
    PIC.sel = math.max(1, math.min(PIC.sel or 1, page and #page or 1))
    PIC.selid = page and page[PIC.sel] and page[PIC.sel].id
    g:text(W - 16, 23, (#pages == 0 and 0 or st.page) .. '/' .. #pages, { font = FM, bold = true, align = 'right' })
  else
    PIC.draw_main_top(g)
  end
  PIC.draw_main_cards(g, page)
  if PIC.btn then
    PIC.btn_bar(g, { { 'left', 'Previous', function() PIC.sel_move(-1) end },
      { 'right', 'Next', function() PIC.sel_move(1) end },
      { 'ok', 'Open', function() if PIC.selid and by_id[PIC.selid] then open_article(by_id[PIC.selid]) end end },
      { 'back', 'Menu', function() PIC.menu_main() end } })
    return
  end
  -- second slot: turn the screen (favourites-only lives in Filter)
  pager_bar(g, { page = st.page, count = #pages, rotate = true, pin = st.flt.pin,
    go = function(d) st.page = math.max(1, math.min(#pages, st.page + d)); refresh() end,
    jump = function(n) st.page = n; refresh() end,
    on_fav = function()
      if PIC.can_rotate() then PIC.toggle_screen() else toast('This firmware cannot turn the screen') end
    end,
    on_pin = function() st.flt.pin = not st.flt.pin; st.page = 1; paginate(); refresh() end })
end

-- the touch buttons of the list's header: menu, reload, Filter
function PIC.draw_main_top(g)
  burger(g, W - 46, 26)
  hit(W - 64, 0, 64, TOP_H, function() menu_open = not menu_open; refresh() end)
  -- reload, left of the menu
  reload_icon(g, W - 90, 37, refreshing ~= nil)
  hit(W - 114, 0, 50, TOP_H, function() refresh_all(); refresh() end)
  -- Filter, left of reload; framed thick while a filter is set
  local fa = filter_active(st.flt)
  g:text(W - 162, 23, 'Filter', { font = FM, align = 'center', bold = fa })
  g:rect(W - 204, 17, 84, 40, { radius = 8, line_width = fa and 3 or 1 })
  hit(W - 208, 0, 94, TOP_H, function() mode = 'filter'; refresh() end)
end

-- the cards of a page (or what to do when there are none)
function PIC.draw_main_cards(g, page)
  if not page then
    local msg
    if refreshing then msg = 'Fetching feeds\226\128\166'
    elseif #cfg.sources == 0 then msg = 'No sources yet. Open the menu' .. (PIC.btn and ' (Back button)' or ' (top right)') .. ' \226\134\146 Settings \226\134\146 Sources to add feeds.'
    elseif #items == 0 then msg = 'Nothing loaded yet. Open the menu' .. (PIC.btn and ' (Back button)' or ' (top right)') .. ' and choose Refresh now.'
    else msg = 'No news matches this filter.' end
    local y = H * 3 // 8
    for _, l in ipairs(wrap(msg, FM, W - 80)) do g:text(W // 2, y, l, { font = FM, align = 'center' }); y = y + 30 end
    for _, s in ipairs(cfg.sources) do
      if s.err and y < NAV_Y - 30 then
        g:text(W // 2, y + 10, ellipsize(FS, s.title .. ': ' .. s.err, W - 40), { font = FS, align = 'center' }); y = y + 22
      end
    end
  elseif page.big then
    want_img(page[1])
    draw_big(g, page[1], CY, CH)
  else
    local total = 0
    for _, it in ipairs(page) do total = total + short_h(it) end
    local extra = math.max(0, CH - total - GAP * (#page - 1))
    local y = CY
    for _, it in ipairs(page) do
      -- spare room shows more of the summary, but a card never grows past its whole text
      local full = short_h(it) + (#card_wrap(it).sum - math.min(SUM_LINES, #card_wrap(it).sum)) * 20
      local h = math.min(short_h(it) + extra // #page, full)
      draw_short(g, it, y, h)
      y = y + h + GAP
    end
  end
end

-- article: lines laid out once, then cut into pages
local function layout_article(it)
  extend()
  local lines = {}
  local function add(kind, text, f, bold, h) lines[#lines + 1] = { kind = kind, text = text, f = f, bold = bold, h = h } end
  for _, l in ipairs(wrap(it.t, FL, W - 40, true)) do add('text', l, FL, true, 32) end
  add('text', meta_line(it), FS, false, 30)
  local comic = PIC.is_comic(it)
  if has_pic(it) then
    -- a portrait picture may grow until only PIC.art_text is left on the first page; a comic has
    -- no text, so it takes the whole page
    if not PIC.btn then lines[#lines + 1] = { kind = 'zoom', h = PIC.ZBAR_H } end   -- Page / Width / Height (touch)
    local cap = NAV_Y - CY - 8 - 14 - (comic and 0 or PIC.art_text)
    for _, l in ipairs(lines) do cap = cap - l.h end
    get_img(it)
    local _, ph = PIC.fit(it, W - 48, cap)
    lines[#lines + 1] = { kind = 'img', h = ph + 14, cap = cap }
    if comic then return { it = it, lines = lines, pages = { 1 }, page = 1 } end
  end
  local body = clean(body_of(it))
  if body == '' then body = 'This feed carries no text for this item. Use Link for its address.' end
  for para in (body .. '\n\n'):gmatch('(.-)\n\n') do
    if para:match('%S') then
      for _, l in ipairs(wrap(para, FM, W - 40)) do add('text', l, FM, false, 28) end
      add('gap', nil, nil, nil, 12)
    end
  end
  local pgs, y0, used = { 1 }, 0, 0
  local avail = NAV_Y - CY - 8
  for k, l in ipairs(lines) do
    if used + l.h > avail and used > 0 then
      pgs[#pgs + 1] = k; used = 0
    end
    if not (used == 0 and l.kind == 'gap') then used = used + l.h end
  end
  return { it = it, lines = lines, pages = pgs, page = 1 }
end

open_article = function(it)
  art = layout_article(it)
  scrub = false
  set_read(it, true)
  mode = 'article'
  if st.flt.read ~= 'all' then paginate() end
  -- buttons: a comic opens as its picture fitted to the width (paged one way only), on a screen
  -- turned to suit its shape
  if PIC.btn and PIC.is_comic(it) and has_pic(it) then
    art.zoom, art.zx, art.zy = 'w', 0, 0
    PIC.auto_turn(it)
  end
  refresh()
end

local function close_article()
  if PIC.prev_screen then              -- undo the turn made for a comic
    cfg.screen, PIC.prev_screen = PIC.prev_screen, nil
    PIC.reorient()
  end
  art = nil; mode = 'main'; scrub = false; paginate()
  -- stay on the page holding the item just read when it is still there
  refresh()
end

local function show_qr(link)
  if not link or link == '' then toast('No link for this item'); return end
  local ok, im = pcall(function() return ctx.qr:encode(link) end)
  qr = { img = ok and im or nil, link = link }
  refresh()
end

PIC.ZBAR_H = 48
PIC.ZMODES = { { nil, 'page' }, { 'w', 'width' }, { 'h', 'height' } }

-- the zoom mode icons, centred on cx, cy: a page with lines (fit to the page), <-> (fit to the
-- width), and the same arrow upright (fit to the height)
function PIC.zicon(g, kind, cx, cy)
  if kind == 'page' then
    local x, y = cx - 8, cy - 11
    g:polygon({ x, y, x + 11, y, x + 16, y + 5, x + 16, y + 22, x, y + 22 }, { line_width = 2 })
    g:polyline({ x + 11, y, x + 11, y + 5, x + 16, y + 5 }, { line_width = 1 })
    for k = 0, 2 do g:line(x + 3, y + 9 + k * 4, x + 13, y + 9 + k * 4) end
    return
  end
  local wide = kind == 'width'
  local function P(a, b) if wide then return cx + a, cy + b end; return cx + b, cy + a end
  local x1, y1 = P(-13, 0); local x2, y2 = P(13, 0)
  g:line(x1, y1, x2, y2, { line_width = 2 })
  for _, s in ipairs({ -1, 1 }) do
    local ax, ay = P(13 * s, 0); local bx, by = P(7 * s, -6); local dx, dy = P(7 * s, 6)
    g:polygon({ ax, ay, bx, by, dx, dy }, { fill = true })
    local ex1, ey1 = P(16 * s, -8); local ex2, ey2 = P(16 * s, 8)
    g:line(ex1, ey1, ex2, ey2, { line_width = 2 })
  end
end

-- the view a zoomed picture is shown in (under the zoom buttons, above the bottom bar)
function PIC.zview()
  local VX, VY = 8, CY + (PIC.btn and 0 or PIC.ZBAR_H)   -- buttons mode has no zoom buttons
  return VX, VY, W - 16, NAV_Y - 4 - VY
end

-- the scale (shown size / full-size copy) the picture is seen at now; nil until the copy is here
function PIC.cur_scale(it)
  local d = PIC.mdim[it.id]
  if not d then return nil end
  local _, _, VW, VH = PIC.zview()
  if art.zoom == 's' then return art.zs end
  if art.zoom == 'w' then return VW / d[1] end
  if art.zoom == 'h' then return VH / d[2] end
  for _, l in ipairs(art.lines) do
    if l.kind == 'img' then local pw = PIC.fit(it, W - 48, l.cap); return pw / d[1] end
  end
  return VW / d[1]
end

-- the magnifier: dir = 1 (+), -1 (-) or 0 (1:1, the full-size copy's own pixels)
function PIC.magnify(it, dir)
  if not PIC.get_zoom(it) then
    -- the full-size copy is not here yet: fetch it, then magnify once it has arrived
    PIC.want_zoom(it)
    if PIC.zstate[it.id .. '-m'] == 'fail' then toast('The full-size picture is not available'); return end
    toast('Downloading the full-size picture\226\128\166')
    local tries = 0
    local function again()
      tries = tries + 1
      if not (art and art.it == it) then return end
      if PIC.get_zoom(it) then PIC.magnify(it, dir)
      elseif tries < 40 and PIC.zstate[it.id .. '-m'] == 'loading' then pcall(function() ctx:after(1000, again) end) end
    end
    pcall(function() ctx:after(1000, again) end)
    return
  end
  local d = PIC.mdim[it.id]
  local most = math.min(3, 4096 / math.max(d[1], d[2]))      -- the reader draws up to 4096 px
  local cur, s = PIC.cur_scale(it) or 1, 1
  if dir > 0 then
    s = nil
    for _, v in ipairs(PIC.ZSTEPS) do if v > cur * 1.02 then s = v; break end end
    s = math.min(s or most, most)
  elseif dir < 0 then
    s = PIC.ZSTEPS[1]
    for _, v in ipairs(PIC.ZSTEPS) do if v < cur * 0.98 then s = v end end
  end
  -- keep the middle of the view in the middle at the new scale
  if art.zoom == 's' and art.zgeo then
    local _, _, VW, VH = PIC.zview()
    local f = s / cur
    art.zx = ((art.zx or 0) + VW / 2) * f - VW / 2
    art.zy = ((art.zy or 0) + VH / 2) * f - VH / 2
  else
    art.zx, art.zy = 0, 0
  end
  art.zoom, art.zs = 's', s
  toast(math.floor(s * 100 + 0.5) .. ' %')
  refresh()
end

-- a magnifying glass with + or - in the lens
function PIC.lens(g, cx, cy, plus)
  g:circle(cx - 3, cy - 3, 10, { line_width = 2 })
  g:line(cx + 4, cy + 4, cx + 12, cy + 12, { line_width = 4 })
  g:line(cx - 8, cy - 3, cx + 2, cy - 3, { line_width = 2 })
  if plus then g:line(cx - 3, cy - 8, cx - 3, cy + 2, { line_width = 2 }) end
end

-- the zoom buttons above a picture: Page (the picture fitted to the page, with the text),
-- Width / Height (the larger picture alone), and the magnifier: - / + / 1:1. Zoomed pictures
-- are scrolled with the arrows, swipes and side buttons.
function PIC.zoom_bar(g, it, y)
  local x, bw = 16, 52
  for _, z in ipairs(PIC.ZMODES) do
    local on = art.zoom == z[1]
    g:rect(x, y + 4, bw, 38, { radius = 8, line_width = on and 3 or 1 })
    PIC.zicon(g, z[2], x + bw // 2, y + 23)
    hit(x, y, bw, PIC.ZBAR_H, function()
      art.zoom, art.zx, art.zy, art.zgeo = z[1], 0, 0, nil
      if z[1] then PIC.want_zoom(it, z[1]) end
      refresh()
    end)
    x = x + bw + 6
  end
  x = x + 6
  local one = art.zoom == 's' and art.zs == 1
  for _, b in ipairs({ { -1, 52 }, { 1, 52 }, { 0, 58 } }) do
    local on = b[1] == 0 and one
    g:rect(x, y + 4, b[2], 38, { radius = 8, line_width = on and 3 or 1 })
    if b[1] == 0 then g:text(x + b[2] // 2, y + 11, '1:1', { font = FM, align = 'center', bold = on })
    else PIC.lens(g, x + b[2] // 2, y + 23, b[1] > 0) end
    hit(x, y, b[2], PIC.ZBAR_H, function() PIC.magnify(it, b[1]) end)
    x = x + b[2] + 6
  end
end

-- a zoomed picture under the header: drawn whole, shifted by the scroll position, the parts
-- outside the view then covered in white (the header, zoom buttons and bottom bar go on top).
-- Larger than the view both ways, it is read in steps across, then down.
function PIC.draw_zoom(g, it)
  local m, zs = art.zoom, art.zs
  local VX, VY, VW, VH = PIC.zview()
  want_img(it)                      -- finds the picture's address (a comic's page) when needed
  PIC.want_zoom(it)
  local im = PIC.get_zoom(it)
  if not im then
    local s = PIC.zstate[it.id .. '-m'] == 'fail' and 'Zoomed picture not available'
      or 'Loading the full-size picture\226\128\166'
    g:text(W // 2, VY + VH // 2 - 12, s, { font = FM, align = 'center' })
    art.zcount, art.zpage, art.zgeo = 1, 1, nil
    return
  end
  local iw, ih = math.max(1, tonumber(im.width) or 1), math.max(1, tonumber(im.height) or 1)
  local dw, dh
  if m == 'w' then dw = VW; dh = math.max(1, ih * VW // iw)
  elseif m == 'h' then dh = VH; dw = math.max(1, iw * VH // ih)
  else dw, dh = math.floor(iw * zs), math.floor(ih * zs) end   -- the magnifier: zs x the full-size copy
  local k = math.min(1, 4096 / math.max(dw, dh))
  dw, dh = math.max(1, math.floor(dw * k)), math.max(1, math.floor(dh * k))
  local sx, sy = math.max(40, VW * 85 // 100), math.max(40, VH * 85 // 100)   -- steps keep 15 % of the last view
  local mx, my = math.max(0, dw - VW), math.max(0, dh - VH)
  local cols, rows = 1 + (mx + sx - 1) // sx, 1 + (my + sy - 1) // sy
  art.zgeo = { mx = mx, my = my, sx = sx, sy = sy, cols = cols, rows = rows }
  art.zcount = cols * rows
  -- the scroll position (art.zx, art.zy) is free (drags); the counter shows the nearest step
  art.zx = math.max(0, math.min(mx, math.floor(art.zx or 0)))
  art.zy = math.max(0, math.min(my, math.floor(art.zy or 0)))
  local c = (art.zx >= mx and mx > 0) and cols - 1 or math.min(cols - 1, (art.zx + sx // 2) // sx)
  local r = (art.zy >= my and my > 0) and rows - 1 or math.min(rows - 1, (art.zy + sy // 2) // sy)
  art.zpage = r * cols + c + 1
  local x = VX - art.zx + (mx == 0 and (VW - dw) // 2 or 0)
  local y = VY - art.zy
  g:image(im, x, y, { w = dw, h = dh })
  g:rect(0, 0, W, VY, { fill = true, color = 0 })
  g:rect(0, VY + VH, W, H - VY - VH, { fill = true, color = 0 })
  g:rect(0, VY, VX, VH, { fill = true, color = 0 })
  g:rect(VX + VW, VY, W - VX - VW, VH, { fill = true, color = 0 })
  -- arrows at the edges that lead somewhere (tap the edge to go that way)
  local function mark(cx, cy, dx, dy)
    g:circle(cx, cy, 16, { fill = true, color = 0 })
    g:circle(cx, cy, 16, { line_width = 2 })
    local px, py = -dy, dx
    g:polygon({ cx + dx * 8, cy + dy * 8, cx - dx * 5 + px * 8, cy - dy * 5 + py * 8, cx - dx * 5 - px * 8, cy - dy * 5 - py * 8 }, { fill = true })
  end
  if art.zx > 0 then mark(VX + 22, VY + VH // 2, -1, 0) end
  if art.zx < mx then mark(VX + VW - 22, VY + VH // 2, 1, 0) end
  if art.zy > 0 then mark(VX + VW // 2, VY + 22, 0, -1) end
  if art.zy < my then mark(VX + VW // 2, VY + VH - 22, 0, 1) end
end

-- move the zoomed picture one step: dx, dy = -1 / 0 / 1 (the edge taps)
function PIC.zmove(dx, dy)
  local z = art and art.zgeo
  if not z then return end
  art.zx = math.max(0, math.min(z.mx, (art.zx or 0) + dx * z.sx))
  art.zy = math.max(0, math.min(z.my, (art.zy or 0) + dy * z.sy))
  refresh()
end

-- reading order (arrows, side buttons): across the row, then the next row from its left end
function PIC.zstep(d)
  local z = art and art.zgeo
  if not z then return end
  local x, y = art.zx or 0, art.zy or 0
  if d > 0 then
    if x < z.mx then x = math.min(z.mx, x + z.sx)
    elseif y < z.my then x, y = 0, math.min(z.my, y + z.sy) end
  else
    if x > 0 then x = math.max(0, x - z.sx)
    elseif y > 0 then x, y = z.mx, math.max(0, y - z.sy) end
  end
  art.zx, art.zy = x, y
  refresh()
end

-- jump to step k (the page scrollbar)
function PIC.zjump(k)
  local z = art and art.zgeo
  if not z then return end
  local r, c = (k - 1) // z.cols, (k - 1) % z.cols
  art.zx, art.zy = math.min(z.mx, c * z.sx), math.min(z.my, r * z.sy)
  refresh()
end

-- a drag that started on the zoomed picture moves it with the finger
function PIC.zpan(ev)
  if not (mode == 'article' and art and art.zoom and art.zgeo) then return false end
  local VX, VY, VW, VH = PIC.zview()
  local x0, y0 = ev.down_x, ev.down_y
  if not (x0 and y0) or x0 < VX or x0 >= VX + VW or y0 < VY or y0 >= VY + VH then return false end
  art.zx = (art.zx or 0) - ((ev.x or x0) - x0)
  art.zy = (art.zy or 0) - ((ev.y or y0) - y0)
  refresh()
  return true
end

-- the lines of the article's current page (text, zoom buttons, picture)
function PIC.draw_art_lines(g, it)
  local first = art.pages[art.page]
  local last = (art.pages[art.page + 1] or (#art.lines + 1)) - 1
  local y = CY
  local relayout = false
  for k = first, last do
    local l = art.lines[k]
    if l.kind == 'text' then g:text(20, y, l.text, { font = l.f, bold = l.bold })
    elseif l.kind == 'zoom' then PIC.zoom_bar(g, it, y)
    elseif l.kind == 'img' then
      want_img(it)
      if draw_picture(g, it, 24, y + 4, W - 48, l.cap) + 14 ~= l.h then relayout = true end
    end
    if not (k == first and l.kind == 'gap') then y = y + l.h end
  end
  -- the picture arrived with another height than laid out: lay the text out again around it
  if relayout then
    local pg = art.page
    art = layout_article(it)
    art.page = math.min(pg, #art.pages)
    pcall(function() ctx:after(10, refresh) end)
  end
end

-- buttons: the article's header shows where you are; its actions are in the menu (Back)
function PIC.art_top_btn(g, it, pg, n)
  header(g, '', nil, nil)
  g:text(16, 20, ellipsize(FM, src_title(it), W - 200, true), { font = FM, bold = true })
  g:text(W - 16, 20, pg .. '/' .. n, { font = FM, bold = true, align = 'right' })
  local x = W - 24 - mw(FM, pg .. '/' .. n, true) - 24
  if flags.pin[it.id] then pin(g, x, 36, 24, true); x = x - 36 end
  if flags.fav[it.id] then heart(g, x, 39, 24, true) end
end

local function draw_article(g)
  local it = art.it
  if art.zoom then PIC.draw_zoom(g, it) end
  if PIC.btn then
    local zoomed = art.zoom ~= nil
    local pg, n = zoomed and (art.zpage or 1) or art.page, zoomed and (art.zcount or 1) or #art.pages
    PIC.art_top_btn(g, it, pg, n)
    local function step(d)
      if zoomed then PIC.zstep(d) else art.page = math.max(1, math.min(#art.pages, art.page + d)); refresh() end
    end
    PIC.btn_bar(g, { { 'left', 'Previous', function() step(-1) end }, { 'right', 'Next', function() step(1) end },
      { 'ok', 'Close', function() close_article() end }, { 'back', 'Menu', function() PIC.menu_article(it) end } })
    if zoomed then return end
    PIC.draw_art_lines(g, it)
    return
  end
  header(g, '', nil, close_article)
  -- Archive / Unarchive and Link (QR code of the address), top right
  local archived = flags.arch[it.id] ~= nil
  local alabel = archived and 'Unarchive' or 'Archive'
  local aw = mw(FM, alabel) + 24
  local ax = W - 112 - aw
  g:text(ax + aw // 2, 23, alabel, { font = FM, align = 'center' })
  g:rect(ax, 17, aw, 40, { radius = 8, line_width = archived and 3 or 1 })
  hit(ax - 4, 0, aw + 8, TOP_H, function()
    flags.arch[it.id] = (not archived) and now() or nil
    save_flags()
    toast(archived and 'Back in the list' or 'Archived')
    close_article()
  end)
  g:text(W - 60, 23, 'Link', { font = FM, align = 'center' })
  g:rect(W - 104, 17, 88, 40, { radius = 8 })
  hit(W - 108, 0, 108, TOP_H, function() show_qr(it.l) end)
  -- favourite heart, top right left of Archive (as on the cards); the bar's slot turns the screen
  heart(g, ax - 30, 38, 30, flags.fav[it.id])
  hit(ax - 58, 0, 54, TOP_H, function() toggle_fav(it); refresh() end)
  local function rotate()
    if PIC.can_rotate() then PIC.toggle_screen() else toast('This firmware cannot turn the screen') end
  end
  if art.zoom then
    -- the zoomed picture: a tap near an edge moves that way (left / right win the corners), a drag
    -- on it moves it (on_input), the bar's arrows and page number go in reading order
    local VX, VY, VW, VH = PIC.zview()
    local E = 80
    hit(0, VY, W, E, function() PIC.zmove(0, -1) end)
    hit(0, VY + VH - E, W, E + 4, function() PIC.zmove(0, 1) end)
    hit(0, VY, VX + E, VH, function() PIC.zmove(-1, 0) end)
    hit(VX + VW - E, VY, W - VX - VW + E, VH, function() PIC.zmove(1, 0) end)
    PIC.zoom_bar(g, it, CY)
    pager_bar(g, { page = art.zpage or 1, count = art.zcount or 1, rotate = true, pin = flags.pin[it.id], go = PIC.zstep,
      jump = PIC.zjump, on_fav = rotate,
      on_pin = function() toggle_pin(it); refresh() end })
    return
  end
  local n = #art.pages
  local function go(d) art.page = math.max(1, math.min(n, art.page + d)); refresh() end
  -- tapping the left / right edge of the text also turns pages; registered before the lines, so
  -- the zoom buttons (which reach both edges) take their taps first
  hit(0, CY, 90, NAV_Y - CY, function() go(-1) end)
  hit(W - 90, CY, 90, NAV_Y - CY, function() go(1) end)
  PIC.draw_art_lines(g, it)
  pager_bar(g, { page = art.page, count = n, rotate = true, pin = flags.pin[it.id], go = go,
    jump = function(k) art.page = k; refresh() end, on_fav = rotate,
    on_pin = function() toggle_pin(it); refresh() end })
end

-- list screens: rows of { label, value, sub, on, check }
local ROW_H = 66
-- plus: an action for a "+" button at the top right (Sources: add a feed)
local function draw_rows(g, title, rows, back, footer, plus)
  header(g, title, nil, back)
  if plus and not PIC.btn then      -- buttons mode has an "+ Add a feed" row instead
    local bx = W - 60
    g:rect(bx, 17, 44, 40, { radius = 8, line_width = 2 })
    g:line(bx + 12, 37, bx + 32, 37, { line_width = 3 })
    g:line(bx + 22, 27, bx + 22, 47, { line_width = 3 })
    hit(W - 72, 0, 72, TOP_H, plus)
  end
  local per = (NAV_Y - CY) // (ROW_H + 6)
  local np = math.max(1, (#rows + per - 1) // per)
  if rows_page > np then rows_page = np end
  -- buttons: the rows that do something on this page, one of them under the cursor
  PIC.rshown, PIC.rnp = {}, np
  for k = (rows_page - 1) * per + 1, math.min(#rows, rows_page * per) do
    if rows[k].on then PIC.rshown[#PIC.rshown + 1] = rows[k] end
  end
  PIC.rcur = math.max(1, math.min(PIC.rcur or 1, #PIC.rshown))
  local y = CY
  for k = (rows_page - 1) * per + 1, math.min(#rows, rows_page * per) do
    local r = rows[k]
    if r.section then
      g:text(16, y + 30, r.section, { font = FS, bold = true })
      g:line(16, y + 54, W - 16, y + 54)
    else
      g:rect(CX, y, CW, ROW_H, { radius = 8 })
      if PIC.btn and r.on and PIC.rshown[PIC.rcur] == r then
        g:rect(CX + 3, y + 3, CW - 6, ROW_H - 6, { radius = 6, line_width = 4 })
      end
      local tx = CX + 14
      if r.check ~= nil then check(g, tx, y + (ROW_H - 24) // 2, r.check); tx = tx + 38 end
      local vw = r.value and (mw(FM, r.value) + 20) or 0
      if r.sub then
        g:text(tx, y + 8, ellipsize(FM, r.label, CX + CW - 14 - vw - tx), { font = FM })
        g:text(tx, y + 38, ellipsize(FS, r.sub, CX + CW - 14 - vw - tx), { font = FS })
      else
        g:text(tx, y + (ROW_H - 24) // 2, ellipsize(FM, r.label, CX + CW - 14 - vw - tx), { font = FM })
      end
      if r.value then g:text(CX + CW - 14, y + (ROW_H - 24) // 2, r.value, { font = FM, bold = true, align = 'right' }) end
      if r.on then hit(CX, y, CW, ROW_H, r.on) end
    end
    y = y + ROW_H + 6
  end
  if PIC.btn then
    if np > 1 then g:text(W - 16, 23, rows_page .. '/' .. np, { font = FM, bold = true, align = 'right' }) end
    PIC.btn_bar(g, { { 'left', 'Up', function() PIC.rmove(-1) end, 'up' }, { 'right', 'Down', function() PIC.rmove(1) end, 'down' },
      { 'ok', 'Choose', function() local r = PIC.rshown[PIC.rcur]; if r then r.on() end end },
      { 'back', 'Back', function() PIC.back() end } })
    return
  end
  nav_slots(g, true)
  -- footer: Exit (straight back to the news; the header's Back goes up one level) | page arrows |
  -- custom buttons
  g:line(16, NAV_Y + 33, 32, NAV_Y + 49, { line_width = 3 })
  g:line(16, NAV_Y + 49, 32, NAV_Y + 33, { line_width = 3 })
  g:text(42, NAV_Y + 28, 'Exit', { font = FM })
  hit(0, NAV_Y, 120, 82, function() mode = 'main'; rows_page = 1; paginate(); refresh() end)
  local mx = W // 2
  if np > 1 then
    arrow(g, mx - 40, NAV_Y + 41, -1, rows_page > 1)
    g:text(mx, NAV_Y + 28, rows_page .. '/' .. np, { font = FM, align = 'center' })
    arrow(g, mx + 40, NAV_Y + 41, 1, rows_page < np)
    hit(mx - 80, NAV_Y, 80, 82, function() rows_page = math.max(1, rows_page - 1); refresh() end)
    hit(mx, NAV_Y, 80, 82, function() rows_page = math.min(np, rows_page + 1); refresh() end)
  end
  if footer then
    g:text(W - 80, NAV_Y + 28, footer[1], { font = FM, align = 'center', bold = true })
    hit(W - 160, NAV_Y, 160, 82, footer[2])
  end
end

local function goto_mode(m) mode = m; rows_page = 1; PIC.rcur = 1; refresh() end

-- buttons: move the row cursor, on to the next / previous page of rows at either end
function PIC.rmove(d)
  local n = #(PIC.rshown or {})
  local c = (PIC.rcur or 1) + d
  if c > n then
    if rows_page < (PIC.rnp or 1) then rows_page = rows_page + 1; c = 1 else c = n end
  elseif c < 1 then
    if rows_page > 1 then rows_page = rows_page - 1; c = 999 else c = 1 end   -- 999: the page's last row
  end
  PIC.rcur = c
  refresh()
end

local function lock_is_default()
  local ok, v = pcall(function() return ctx.lockscreen:is_default() end)
  return ok and v == true
end

local function add_source(url, cat)
  url = (url or ''):gsub('^%s+', ''):gsub('%s+$', '')
  if url == '' then return end
  if not url:match('^https?://') then url = 'https://' .. url end
  local id = hash(url)
  if src_by_id(id) then toast('Already added'); return end
  local s = { id = id, url = url, title = url:match('^https?://([^/]+)') or url, cat = cat or 'custom', auto = true }
  cfg.sources[#cfg.sources + 1] = s
  save_cfg()
  refresh_sources({ s })
end

local function remove_source(s)
  for k, x in ipairs(cfg.sources) do if x == s then table.remove(cfg.sources, k); break end end
  sremove('f-' .. s.id .. '.json')
  caches[s.id] = nil
  if st.flt.src == s.id then st.flt.src = 'all' end
  save_cfg(); rebuild(); paginate(); prune(); snippets_for_lock()
end

local function cat_options()
  local o = {}
  for _, c in ipairs(CATS) do o[#o + 1] = { c, CAT_LABEL[c] } end
  return o
end

local function source_menu(s)
  open_modal(s.title, {
    { label = 'Category: ' .. CAT_LABEL[s.cat], on = function()
        pick('Category', cat_options(), s.cat, function(v) s.cat = v; save_cfg(); paginate(); snippets_for_lock(); refresh() end)
      end },
    { label = 'Rename', on = function()
        close_modal()
        pcall(function() PIC.ask_text({ title = 'Source name', text = s.title }, function(c, t)
          if t and t:match('%S') then s.title = one_line(clean(t), 40); s.auto = nil; save_cfg(); refresh() end
        end) end)
      end },
    { label = 'Refresh this source', on = function() close_modal(); refresh_sources({ s }) end },
    { label = 'Remove', on = function()
        close_modal()
        pcall(function() ctx.dialog:confirm({ title = 'Remove source?', text = s.title }, function(c, ok)
          if ok then remove_source(s); refresh() end
        end) end)
      end },
  })
end

------------------------------------------------------------------ feed catalog
-- data/catalog.tsv (in the package): section <TAB> group <TAB> title <TAB> address <TAB> category,
-- every address checked live when the list was made. Browsed from Sources -> Suggested feeds:
-- sections, then a section's feeds under their group headings, each with a check box.
function PIC.catalog()
  if PIC.cat_data then return PIC.cat_data end
  local secs, by = {}, {}
  local ok, s = pcall(function() return ctx.package:read('catalog.tsv') end)
  if ok and type(s) == 'string' then
    for line in (s .. '\n'):gmatch('([^\n]*)\n') do
      local sec, grp, title, url, cat = line:gsub('\r$', ''):match('^([^\t]+)\t([^\t]+)\t([^\t]+)\t([^\t]+)\t?([^\t]*)')
      if url then
        local S = by[sec]
        if not S then S = { name = sec, groups = {}, gby = {}, n = 0 }; by[sec] = S; secs[#secs + 1] = S end
        local G = S.gby[grp]
        if not G then G = { name = grp, feeds = {} }; S.gby[grp] = G; S.groups[#S.groups + 1] = G end
        G.feeds[#G.feeds + 1] = { title = title, url = url, cat = CAT_LABEL[cat] and cat or 'custom' }
        S.n = S.n + 1
      end
    end
  end
  -- without the data file (an old package), the built-in suggestions
  if #secs == 0 then
    local G = { name = 'Suggested', feeds = {} }
    for _, sg in ipairs(SUGGEST) do G.feeds[#G.feeds + 1] = { title = sg.title, url = sg.url, cat = sg.cat } end
    secs[1] = { name = 'Suggested feeds', groups = { G }, n = #G.feeds }
  end
  PIC.cat_data = secs
  return secs
end

-- tick / untick a catalog feed; new ones are fetched together a moment later (PIC.fetch_new)
function PIC.toggle_feed(f)
  local s = src_by_id(hash(f.url))
  if s then remove_source(s); refresh(); return end
  local n = { id = hash(f.url), url = f.url, title = f.title, cat = f.cat }
  cfg.sources[#cfg.sources + 1] = n
  save_cfg()
  pcall(function() if PIC.new_timer then PIC.new_timer:cancel() end end)
  local ok, h = pcall(function() return ctx:after(2500, function() PIC.new_timer = nil; PIC.fetch_new() end) end)
  PIC.new_timer = ok and h or nil
  refresh()
end

-- fetch the sources that have nothing yet (each once per session; a running refresh picks them
-- up when it ends)
PIC.tried = {}
function PIC.fetch_new()
  if refreshing then return end
  local list = {}
  for _, s in ipairs(cfg.sources) do
    if not caches[s.id] and not PIC.tried[s.id] then PIC.tried[s.id] = true; list[#list + 1] = s end
  end
  if #list > 0 then refresh_sources(list) end
end

-- how many of a section's feeds are subscribed
function PIC.sec_count(S)
  local k = 0
  for _, G in ipairs(S.groups) do for _, f in ipairs(G.feeds) do if src_by_id(hash(f.url)) then k = k + 1 end end end
  return k
end

local function suggestions() goto_mode('catalog') end

local function ask_url()
  pcall(function()
    PIC.ask_text({ title = 'Feed address (RSS or Atom)', text = 'https://' }, function(c, t)
      if not t or not t:match('%S') or t == 'https://' then return end
      pick('Category for this feed', cat_options(), 'custom', function(cat) add_source(t, cat); refresh() end)
    end)
  end)
end

local CLOCK_STYLES = { { 'segments', 'Bold segments' }, { 'thin', 'Thin segments' }, { 'rounded', 'Rounded segments' },
  { 'outline', 'Outline segments' }, { 'stroke', 'Pen strokes' }, { 'pen_thin', 'Thin pen strokes' } }
-- outline fonts for the lock screen clock: data/clockfont_<id>.txt, made by tools/make_clockfonts.py
-- (same ids and labels); only those in the package are offered
-- (one table: the main chunk is at Lua's limit of 200 locals)
local CLK = {}
CLK.FONTS = { { 'playfair', 'Serif: Playfair Display' }, { 'abril', 'Serif, heavy: Abril Fatface' },
  { 'cinzel', 'Roman capitals: Cinzel' }, { 'montserrat', 'Sans: Montserrat' }, { 'bebas', 'Sans, condensed: Bebas Neue' },
  { 'josefin', 'Sans, geometric: Josefin Sans' }, { 'bangers', 'Comic: Bangers' }, { 'comicneue', 'Comic, handwritten: Comic Neue' },
  { 'shrikhand', 'Pop art: Shrikhand' }, { 'bungee', 'Pop art, sign: Bungee' }, { 'monoton', 'Retro neon: Monoton' },
  { 'lobster', 'Script: Lobster' }, { 'pacifico', 'Script, surf: Pacifico' }, { 'fraktur', 'Blackletter: UnifrakturMaguntia' },
  { 'orbitron', 'Sci-fi: Orbitron' } }
for _, f in ipairs(CLK.FONTS) do
  local ok, has = pcall(function() return ctx.package:exists('clockfont_' .. f[1] .. '.txt') end)
  if ok and has then CLOCK_STYLES[#CLOCK_STYLES + 1] = { 'f:' .. f[1], f[2] } end
end
CLK.EFFECTS = { { 'solid', 'Solid' }, { 'outline', 'Outline' }, { 'shadow', 'Outline with shadow' },
  { 'pop', 'Pop art (shadow, halftone dots)' } }
CLK.POS = { { 'center', 'Top centre' }, { 'left', 'Top left' }, { 'right', 'Top right' } }
CLK.DATE_POS = { { 'below', 'Below the time' }, { 'side', 'Beside the time' } }
CLK.DATE_FONTS = { { 'clock', 'The clock\'s font' }, { 'system', 'The reader\'s font' } }
CLK.WVIEW = { { 'text', 'Text: now, high and low' }, { 'graph', 'Meteogram: hour by hour' } }
CLK.WHOURS = { { 24, 'Next 24 hours' }, { 36, 'Next 36 hours' }, { 48, 'Next 48 hours' } }
CLK.WPOS = { { 'above', 'Above the news' }, { 'bottom', 'At the bottom' } }
local CLOCK_SIZES = { { 'S', 'Small' }, { 'M', 'Medium' }, { 'L', 'Large' } }
local DATE_SIZES = { { 'small', 'Small' }, { 'medium', 'Medium' }, { 'large', 'Large' } }
local function opt_label(list, v) for _, o in ipairs(list) do if o[1] == v then return o[2] end end; return tostring(v) end
local function lock_changed() save_cfg(); snippets_for_lock(); refresh() end

-- the weather place: typed, looked up with Open-Meteo's geocoding, chosen from the matches
local function ask_location()
  pcall(function()
    PIC.ask_text({ title = 'City for the weather', text = cfg.weather.name or '' }, function(c, t)
      if not t or not t:match('%S') then return end
      toast('Looking up ' .. one_line(clean(t), 30) .. '\226\128\166')
      net_get('https://geocoding-api.open-meteo.com/v1/search?count=8&language=en&format=json&name=' .. urlenc(one_line(t)), function(res)
        local d = (not bad(res)) and jdec(res.body)
        local list = type(d) == 'table' and type(d.results) == 'table' and d.results or {}
        if #list == 0 then toast(bad(res) and ('Lookup failed: ' .. bad(res)) or 'Place not found'); return end
        local rows = {}
        for _, r in ipairs(list) do
          local parts = {}
          for _, p in ipairs({ r.name, r.admin1, r.country_code or r.country }) do
            if type(p) == 'string' and p ~= '' then parts[#parts + 1] = p end
          end
          rows[#rows + 1] = { label = clean(table.concat(parts, ', ')), on = function()
            close_modal()
            local w = cfg.weather
            w.name, w.lat, w.lon, w.on = clean(tostring(r.name or '?')), tonumber(r.latitude), tonumber(r.longitude), true
            lock_changed()
            fetch_weather(refresh)
          end }
        end
        open_modal('Choose the place', rows)
      end)
    end)
  end)
end

local function settings_rows()
  if mode == 'settings' then
    return 'Settings', {
      { label = 'Sources & categories', sub = #cfg.sources .. ' feeds', value = '\226\128\186', on = function() goto_mode('sources') end },
      { label = 'Refresh', sub = 'on battery, on a charger, retries', value = refresh_label(PIC.interval()), on = function() goto_mode('refresh') end },
      { label = 'Screensaver', sub = lock_is_default() and 'in use as lock screen' or 'clock + news on the lock screen', value = '\226\128\186', on = function() goto_mode('lock') end },
      { label = 'Controls', sub = (PIC.btn and 'buttons' or 'touch') .. ((cfg.controls or 'auto') == 'auto' and ' (detected)' or ' (chosen)'),
        value = '\226\128\186', on = function() goto_mode('controls') end },
      { label = 'Font', sub = cfg.font == 'ttf' and (PIC.ttf_ok and 'the .ttf chosen in Ink App \226\134\146 Fonts'
            or 'no .ttf found: put one in fonts/ on the card') or 'the reader\'s built-in font',
        value = cfg.font == 'ttf' and 'Reader .ttf' or 'Built-in', on = function()
          pick('Font', { { 'system', 'Built-in font' }, { 'ttf', 'Reader .ttf font (Ink App \226\134\146 Fonts)' } }, cfg.font, function(v)
            cfg.font = v; save_cfg(); PIC.apply_font()
            if v == 'ttf' and not PIC.ttf_ok then toast('No .ttf font: put one in fonts/ on the card, pick it in Ink App \226\134\146 Fonts') end
            refresh()
          end)
        end },
      { label = 'Order', sub = PIC.ORDER_SUB[cfg.order] or '', value = opt_label(PIC.ORDERS, cfg.order), on = function()
          pick('Order of the news', PIC.ORDERS, cfg.order, function(v)
            cfg.order = v; save_cfg(); st.page = 1; paginate(); refresh()
          end)
        end },
      { label = 'Storage', sub = 'cache, pinned, pictures', value = '\226\128\186', on = function() goto_mode('storage') end },
    }, function() goto_mode('main') end
  elseif mode == 'controls' then
    local CTRL = { { 'auto', 'Automatic' }, { 'touch', 'Touch' }, { 'buttons', 'Buttons only' } }
    return 'Controls', {
      { label = 'Controls', sub = 'now: ' .. (PIC.btn and 'buttons (Left, Right, OK, Back)' or 'touch'),
        value = opt_label(CTRL, cfg.controls or 'auto'), on = function()
          pick('Controls', CTRL, cfg.controls or 'auto', function(v) cfg.controls = v; save_cfg(); PIC.set_controls() end)
        end },
      { label = 'Button order', sub = 'the four buttons left to right: the bar matches them',
        value = cfg.key_order == 'nav-ok-back' and 'Pages left' or 'Pages right', on = function()
          pick('Button order (left to right)', PIC.KEY_ORDERS, cfg.key_order, function(v) cfg.key_order = v; save_cfg(); refresh() end)
        end },
      { label = 'This reader', sub = 'model ' .. PIC.model .. ' \194\183 touchscreen: ' .. (PIC.touch and 'yes' or 'no')
        .. (PIC.forced and ' (emulated)' or '') },
      { label = 'Button test', sub = 'shows what each button sends (for bug reports)', value = '\226\128\186',
        on = function() PIC.klog = {}; PIC.kback = 0; goto_mode('keytest') end },
    }, function() goto_mode('settings') end
  elseif mode == 'catalog' then
    local rows = {}
    for k, S in ipairs(PIC.catalog()) do
      local have = PIC.sec_count(S)
      rows[#rows + 1] = { label = S.name, sub = S.n .. ' feeds' .. (have > 0 and (' \194\183 ' .. have .. ' added') or ''),
        value = '\226\128\186', on = function() PIC.cat_sec = k; goto_mode('catsec') end }
    end
    return 'Suggested feeds', rows, function() goto_mode('sources') end
  elseif mode == 'catsec' or mode == 'catgrp' then
    local S = PIC.catalog()[PIC.cat_sec or 1]
    local rows = {}
    local function feeds(G)
      for _, f in ipairs(G.feeds) do
        rows[#rows + 1] = { label = f.title, check = src_by_id(hash(f.url)) ~= nil, on = function() PIC.toggle_feed(f) end }
      end
    end
    if mode == 'catgrp' then
      local G = S.groups[PIC.cat_grp or 1]
      feeds(G)
      return G.name, rows, function() goto_mode('catsec') end
    end
    if S.n > 16 and #S.groups > 1 then
      -- a large section lists its groups first (World, Europe, USA, ...)
      for k, G in ipairs(S.groups) do
        local have = 0
        for _, f in ipairs(G.feeds) do if src_by_id(hash(f.url)) then have = have + 1 end end
        rows[#rows + 1] = { label = G.name, sub = #G.feeds .. ' feeds' .. (have > 0 and (' \194\183 ' .. have .. ' added') or ''),
          value = '\226\128\186', on = function() PIC.cat_grp = k; goto_mode('catgrp') end }
      end
    else
      for _, G in ipairs(S.groups) do rows[#rows + 1] = { section = G.name }; feeds(G) end
    end
    return S.name, rows, function() goto_mode('catalog') end
  elseif mode == 'refresh' then
    local function choose(title, key, opts, label0)
      local o = {}
      for _, m in ipairs(opts) do o[#o + 1] = { m, m == 0 and label0 or refresh_label(m) } end
      pick(title, o, cfg[key], function(v) cfg[key] = v; save_cfg(); schedule_refresh(); refresh() end)
    end
    local chg = PIC.charging()
    local missed = st.missed and ('missed at ' .. hhmm(st.missed) .. (PIC.due() and (', next try ' .. hhmm(PIC.due())) or '')) or nil
    local rows = {
      { label = 'On battery', sub = 'how often feeds are fetched' .. (chg and '' or ' (now)'),
        value = refresh_label(cfg.refresh), on = function() choose('Refresh on battery', 'refresh', REFRESH_OPTS) end },
      { label = 'On a charger', sub = 'e.g. often, for a reader left on the desk' .. (chg and ' (now)' or ''),
        value = (cfg.refresh_chg or 0) == 0 and 'Same' or refresh_label(cfg.refresh_chg),
        on = function() choose('Refresh on a charger', 'refresh_chg', PIC.CHG_OPTS, 'Same as on battery') end },
      { section = 'When a refresh is missed (no network)' },
      { label = 'Try again after', sub = missed or 'not before the next refresh when Off',
        value = (cfg.retry or 0) == 0 and 'Off' or refresh_label(cfg.retry),
        on = function() choose('Try a missed refresh again after', 'retry', PIC.RETRY_OPTS, 'Off') end },
      { label = 'Try again on a charger', sub = 'as soon as a charger is connected', check = cfg.retry_chg == true,
        on = function() cfg.retry_chg = not cfg.retry_chg; save_cfg(); refresh() end },
      { section = 'Also every day at' },
    }
    -- the set times of day (minutes after midnight): tap one to remove it
    cfg.times = cfg.times or {}
    table.sort(cfg.times)
    rows[#rows + 1] = { label = '+ Add a time', sub = 'e.g. 3:00 or 21:15', on = function()
      pcall(function()
        PIC.ask_text({ title = 'Refresh every day at (HH:MM)', text = '' }, function(c, t)
          if not t or not t:match('%S') then return end
          local m = PIC.parse_time(t)
          if not m then toast('Not a time: use HH:MM, e.g. 21:15'); return end
          for _, x in ipairs(cfg.times) do if x == m then return end end
          cfg.times[#cfg.times + 1] = m
          table.sort(cfg.times)
          save_cfg(); schedule_refresh(); refresh()
        end, 3)
      end)
    end }
    for k, m in ipairs(cfg.times) do
      rows[#rows + 1] = { label = string.format('%02d:%02d', m // 60, m % 60), sub = 'tap to remove', on = function()
        table.remove(cfg.times, k); save_cfg(); schedule_refresh(); refresh()
      end }
    end
    return 'Refresh', rows, function() goto_mode('settings') end
  elseif mode == 'sources' then
    local rows = {}
    for _, cat in ipairs(CATS) do
      local any = false
      for _, s in ipairs(cfg.sources) do
        if s.cat == cat then
          if not any then rows[#rows + 1] = { section = CAT_LABEL[cat] }; any = true end
          local n = caches[s.id] and caches[s.id].items and #caches[s.id].items or 0
          rows[#rows + 1] = { label = s.title, sub = s.err and ('error: ' .. s.err) or (n .. ' items \194\183 ' .. s.url),
            on = function() source_menu(s) end }
        end
      end
    end
    -- "+" (top right): the catalog or a feed address of your own
    local function plus()
      open_modal('Add a feed', {
        { label = 'Suggested feeds (catalog)', on = function() close_modal(); suggestions() end },
        { label = 'Add feed address (RSS / Atom)', on = function() close_modal(); ask_url() end },
      })
    end
    -- buttons cannot reach the "+": it is the first row instead
    if PIC.btn then table.insert(rows, 1, { label = '+ Add a feed', sub = 'from the catalog, or an address of your own', on = plus }) end
    if #rows == 0 then rows[1] = { label = 'No sources yet', sub = 'tap + at the top right to add feeds' } end
    return 'Sources', rows, function() goto_mode('settings') end, nil, plus
  elseif mode == 'lock' then
    local on = lock_is_default()
    local rows = {
      { label = on and 'Lock screen: in use' or 'Use as lock screen', sub = on and 'tap to stop using it' or 'needs Off wallpaper = Default', value = on and 'On' or 'Off', on = function()
          pcall(function() if on then ctx.lockscreen:clear_default() else ctx.lockscreen:set_default() end end)
          snippets_for_lock(); refresh()
        end },
      { label = 'New snippet every', value = cfg.lock_every .. ' min', on = function()
          local o = {}
          for _, m in ipairs(LOCK_EVERY_OPTS) do o[#o + 1] = { m, m .. ' min' } end
          pick('New snippet every', o, cfg.lock_every, function(v) cfg.lock_every = v; save_cfg(); snippets_for_lock(); refresh() end)
        end },
      { section = 'Clock and date' },
      { label = 'Clock style', value = opt_label(CLOCK_STYLES, cfg.clock.style), on = function()
          pick('Clock style', CLOCK_STYLES, cfg.clock.style, function(v) cfg.clock.style = v; lock_changed() end)
        end },
      cfg.clock.style:sub(1, 2) == 'f:' and { label = 'Font effect', value = opt_label(CLK.EFFECTS, cfg.clock.effect), on = function()
          pick('Font effect', CLK.EFFECTS, cfg.clock.effect, function(v) cfg.clock.effect = v; lock_changed() end)
        end } or false,
      { label = 'Clock size', value = opt_label(CLOCK_SIZES, cfg.clock.size), on = function()
          pick('Clock size', CLOCK_SIZES, cfg.clock.size, function(v) cfg.clock.size = v; lock_changed() end)
        end },
      { label = 'Clock position', value = opt_label(CLK.POS, cfg.clock.pos), on = function()
          pick('Clock position', CLK.POS, cfg.clock.pos, function(v) cfg.clock.pos = v; lock_changed() end)
        end },
      { label = 'Date position', value = opt_label(CLK.DATE_POS, cfg.clock.date_pos),
        sub = cfg.clock.date_pos == 'side' and cfg.clock.pos == 'center' and 'beside: needs the clock on the left or right' or nil,
        on = function()
          pick('Date position', CLK.DATE_POS, cfg.clock.date_pos, function(v) cfg.clock.date_pos = v; lock_changed() end)
        end },
      cfg.clock.style:sub(1, 2) == 'f:' and { label = 'Date font', value = opt_label(CLK.DATE_FONTS, cfg.clock.date_font), on = function()
          pick('Date font', CLK.DATE_FONTS, cfg.clock.date_font, function(v) cfg.clock.date_font = v; lock_changed() end)
        end } or false,
      { label = 'Date size', value = opt_label(DATE_SIZES, cfg.clock.date_size), on = function()
          pick('Date size', DATE_SIZES, cfg.clock.date_size, function(v) cfg.clock.date_size = v; lock_changed() end)
        end },
      { label = 'Date in bold', check = cfg.clock.date_bold == true, on = function() cfg.clock.date_bold = not cfg.clock.date_bold; lock_changed() end },
      { section = 'Weather' },
      { label = 'Show weather', check = cfg.weather.on == true, on = function()
          cfg.weather.on = not cfg.weather.on
          if cfg.weather.on and not cfg.weather.lat then lock_changed(); ask_location(); return end
          lock_changed(); fetch_weather(refresh)
        end },
      { label = 'Location', value = ellipsize(FM, cfg.weather.name or 'Not set', 220), on = ask_location,
        sub = (function()
          local wj = jload('weather.json')
          if not (wj and tonumber(wj.t)) then return cfg.weather.name and 'no reading yet' or 'tap to choose a city' end
          return string.format('%d\194\176%s now \194\183 %s', math.floor(wj.t + 0.5), wj.unit == 'F' and 'F' or 'C',
            'updated ' .. hhmm(tonumber(wj.at) or 0))
        end)() },
      { label = 'Units', value = cfg.weather.unit == 'F' and '\194\176F, mph' or '\194\176C, km/h', on = function()
          cfg.weather.unit = cfg.weather.unit == 'F' and 'C' or 'F'; lock_changed(); fetch_weather(refresh)
        end },
      { label = 'Show as', value = cfg.weather.view == 'graph' and 'Meteogram' or 'Text', on = function()
          pick('Show the weather as', CLK.WVIEW, cfg.weather.view, function(v)
            cfg.weather.view = v; lock_changed()
            local wj = jload('weather.json')
            if v == 'graph' and cfg.weather.on and not (wj and tonumber(wj.hs)) then fetch_weather(refresh) end
          end)
        end },
      cfg.weather.view == 'graph' and { label = 'Meteogram hours', value = cfg.weather.hours .. ' h', on = function()
          pick('Meteogram', CLK.WHOURS, cfg.weather.hours, function(v) cfg.weather.hours = v; lock_changed() end)
        end } or false,
      cfg.weather.view == 'graph' and { label = 'Meteogram position', value = opt_label(CLK.WPOS, cfg.weather.gpos), on = function()
          pick('Meteogram position', CLK.WPOS, cfg.weather.gpos, function(v) cfg.weather.gpos = v; lock_changed() end)
        end } or false,
      { section = 'Snippets from' },
    }
    for _, c in ipairs(CATS) do
      rows[#rows + 1] = { label = CAT_LABEL[c], check = cfg.lock_cats[c] == true, on = function()
        cfg.lock_cats[c] = not cfg.lock_cats[c]; save_cfg(); snippets_for_lock(); refresh()
      end }
    end
    local kept = {}                              -- rows shown only with an outline font are false otherwise
    for _, r in ipairs(rows) do if r then kept[#kept + 1] = r end end
    return 'Screensaver', kept, function() goto_mode('settings') end
  elseif mode == 'storage' then
    local ok, u = pcall(function() return ctx.storage:usage() end)
    local used = (ok and type(u) == 'table') and string.format('%.1f MB in %d files', (u.bytes or 0) / 1048576, u.files or 0) or '?'
    local npin = 0
    for _ in pairs(flags.pin) do npin = npin + 1 end
    return 'Storage', {
      { label = 'Cached per source', sub = 'newest items kept per feed', value = tostring(cfg.cache_n), on = function()
          local o = {}
          for _, n in ipairs(CACHE_OPTS) do o[#o + 1] = { n, n .. ' items' } end
          pick('Cached per source', o, cfg.cache_n, function(v)
            cfg.cache_n = v; save_cfg()
            for _, s in ipairs(cfg.sources) do
              local c = caches[s.id]
              if c and c.items and #c.items > v then
                while #c.items > v do table.remove(c.items) end
                jsave('f-' .. s.id .. '.json', c)
              end
            end
            rebuild(); wrapc = {}; paginate(); prune(); refresh()
          end)
        end },
      { label = 'Pinned to keep', sub = npin .. ' pinned now', value = tostring(cfg.pin_n), on = function()
          local o = {}
          for _, n in ipairs(PIN_OPTS) do o[#o + 1] = { n, n .. ' items' } end
          pick('Pinned to keep', o, cfg.pin_n, function(v) cfg.pin_n = v; save_cfg(); refresh() end)
        end },
      { label = 'Download for offline', sub = PIC.OFFLINE_SUB[cfg.offline] or '',
        value = cfg.offline == 'all' and 'Full size' or cfg.offline == 'cards' and 'Cards' or 'Off', on = function()
          pick('Download for offline', PIC.OFFLINE, cfg.offline, function(v)
            cfg.offline = v; save_cfg()
            if v ~= 'off' then PIC.prefetch() end   -- the current items now, not only after the next refresh
            refresh()
          end)
        end },
      { label = 'Pictures', sub = cfg.images and 'cards with pictures, fetched as JPEG' or 'text only', value = cfg.images and 'On' or 'Off', on = function()
          cfg.images = not cfg.images; save_cfg(); paginate(); refresh()
        end },
      { label = 'Clear cache', sub = used, on = function()
          pcall(function() ctx.dialog:confirm({ title = 'Clear cache?', text = 'Favourites and pinned items stay.' }, function(c, yes)
            if not yes then return end
            for _, s in ipairs(cfg.sources) do sremove('f-' .. s.id .. '.json'); caches[s.id] = nil end
            imgstate = {}; PIC.zstate = {}
            rebuild(); wrapc = {}; paginate(); prune(); snippets_for_lock(); refresh()
          end) end)
        end },
    }, function() goto_mode('settings') end
  elseif mode == 'filter' then
    local f = st.flt
    local function cat_opts()
      local o = { { 'all', 'All' } }
      for _, c in ipairs(CATS) do o[#o + 1] = { c, CAT_LABEL[c] } end
      return o
    end
    local src_name = 'All'
    if f.src ~= 'all' then local s = src_by_id(f.src); src_name = s and s.title or '?' end
    local DATES = { { 'any', 'Any time' }, { 'today', 'Today' }, { '24h', 'Last 24 h' }, { 'week', 'Last 7 days' } }
    local READS = { { 'all', 'All' }, { 'unread', 'Unread' }, { 'read', 'Already read' } }
    local function label(list, v) for _, o in ipairs(list) do if o[1] == v then return o[2] end end; return v end
    local function apply() st.page = 1; paginate(); refresh() end
    return 'Filter', {
      { label = 'Category', value = label(cat_opts(), f.cat), on = function() pick('Category', cat_opts(), f.cat, function(v) f.cat = v; apply() end) end },
      { label = 'Source', value = ellipsize(FM, src_name, 200), on = function()
          local o = { { 'all', 'All' } }
          for _, s in ipairs(cfg.sources) do if f.cat == 'all' or s.cat == f.cat then o[#o + 1] = { s.id, s.title } end end
          pick('Source', o, f.src, function(v) f.src = v; apply() end)
        end },
      { label = 'Date', value = label(DATES, f.date), on = function() pick('Date', DATES, f.date, function(v) f.date = v; apply() end) end },
      { label = 'Read', value = label(READS, f.read), on = function() pick('Read', READS, f.read, function(v) f.read = v; apply() end) end },
      { label = 'Favourites only', check = f.fav == true, on = function() f.fav = not f.fav; apply() end },
      { label = 'Pinned only (saved for later)', check = f.pin == true, on = function() f.pin = not f.pin; apply() end },
      { label = 'Archived (show archived news)', check = f.arch == true, on = function() f.arch = not f.arch; apply() end },
      { label = 'Reset filter', on = function() st.flt = { cat = 'all', src = 'all', date = 'any', read = 'all', fav = false, pin = false, arch = false }; apply() end },
    }, function() goto_mode('main') end, { 'Show ' .. #view, function() goto_mode('main') end }
  end
end

local function mark_all_read()
  for _, it in ipairs(view) do flags.read[it.id] = flags.read[it.id] or now() end
  save_flags(); paginate()
end

-- ctx.screen:set_orientation is there from API 2.18 (not in every preview): the menu offers it only then
function PIC.can_rotate()
  local ok, f = pcall(function() return ctx.screen and ctx.screen.set_orientation end)
  return ok and type(f) == 'function'
end

-- ask the firmware to turn the screen to cfg.screen. On the reader the turn takes effect later
-- (the size the callbacks see changes from a later callback), so the layout is not sized here:
-- sync_screen does that from the size the screen reports at each draw and input.
function PIC.turn()
  if not PIC.can_rotate() then return end
  pcall(function() ctx.screen:set_orientation(cfg.screen == 'landscape' and 'landscape' or 'portrait') end)
end

-- size the layout to the screen as it is now; true when it changed
function PIC.sync_screen(force)
  local ok, w, h = pcall(function() return tonumber(ctx.screen.width), tonumber(ctx.screen.height) end)
  if not (ok and w and h and w > 0 and h > 0) then w, h = 480, 800 end
  if w == W and h == H and not force then return false end
  W, H = w, h
  NAV_Y = H - 82
  CH = NAV_Y - TOP_H - 16
  CW = W - 24
  IMG_W = CW - 2 * PAD
  SB.y, SB.w, SB.tw, SB.ty = NAV_Y - 96, W - 24, W - 112, NAV_Y - 36
  wrapc = {}
  scrub = false
  PIC.relayout_keep()
  return true
end

-- lay the list and the open article out again for a new screen size or font, keeping in view
-- what was in view: the list opens the page holding the card that was on top, the article the
-- page holding the line that was on top (by its share of the text, as lines wrap differently)
function PIC.relayout_keep()
  if cfg and st then
    local page = pages[st.page]
    local top = page and page[1] and page[1].id
    paginate()
    if top then
      for k, pg in ipairs(pages) do
        local found = false
        for _, it in ipairs(pg) do if it.id == top then found = true end end
        if found then st.page = k; break end
      end
    end
  end
  if art then
    local share = (art.pages[art.page] - 1) / math.max(1, #art.lines)
    local zoom, zx, zy, zs = art.zoom, art.zx, art.zy, art.zs
    art = layout_article(art.it)
    local want = math.floor(share * #art.lines) + 1
    art.page = 1
    for k, first in ipairs(art.pages) do if first <= want then art.page = k end end
    art.zoom, art.zx, art.zy, art.zs = zoom, zx, zy, zs   -- a zoomed view stays zoomed (the scroll is clamped on draw)
  end
end

function PIC.apply_screen()
  PIC.turn()
  PIC.sync_screen(true)
end

-- the app's fonts: the firmware's built-in small / medium / large, or (cfg.font == 'ttf') the .ttf
-- font the reader uses for apps (Ink App -> Fonts, files in fonts/ on the card), which
-- ctx.fonts:size(px) returns from API 2.17. Its handles carry .px; without a .ttf the call gives
-- back a system font (no .px) and the built-in fonts stay. Pixel sizes keep each font inside the
-- line spacing the layout uses (20 / 24 / 30).
function PIC.apply_font()
  local sys = { font('small'), font('medium'), font('large') }
  PIC.ttf_ok = false
  if cfg.font == 'ttf' then
    extend()                      -- opening a .ttf at new sizes takes a while
    local got = {}
    for k, px in ipairs({ 16, 19, 25 }) do
      local ok, f = pcall(function() return ctx.fonts:size(px) end)
      local okp, real = pcall(function() return f and f.px end)
      if ok and f and okp and real then got[k] = f end
    end
    if got[1] and got[2] and got[3] then sys = got; PIC.ttf_ok = true end
  end
  FS, FM, FL = sys[1], sys[2], sys[3]
  wrapc = {}
  PIC.relayout_keep()
end

function PIC.toggle_screen()
  cfg.screen = cfg.screen == 'landscape' and 'portrait' or 'landscape'
  PIC.prev_screen = nil         -- chosen by hand: it stays after the comic is closed
  save_cfg()
  PIC.reorient()
end

-- turn the screen to cfg.screen and follow it
function PIC.reorient()
  PIC.turn()
  PIC.sync_screen()             -- the emulator turns at once; the reader from a later callback
  refresh()
  -- draws follow the reported size; these redraws pick the turn up once the firmware has done it
  for _, ms in ipairs({ 300, 1000, 2500 }) do
    pcall(function() ctx:after(ms, function() if PIC.sync_screen() then refresh() end end) end)
  end
end

-- buttons: turn the screen to suit a comic, wide ones landscape, tall ones portrait (not saved;
-- close_article turns it back)
function PIC.auto_turn(it)
  if not PIC.can_rotate() then return end
  get_img(it)
  local d = PIC.mdim[it.id] or PIC.dim[it.id]
  if not d then return end
  local want = d[1] > d[2] * 1.2 and 'landscape' or 'portrait'
  if want == cfg.screen then return end
  PIC.prev_screen = PIC.prev_screen or cfg.screen
  cfg.screen = want
  PIC.reorient()
end

local MENU_W, MENU_RH = 250, 58
local function draw_menu(g)
  hits = {}
  hit(0, 0, W, H, function() menu_open = false; refresh() end)
  local entries = {
    { 'Settings', function() menu_open = false; goto_mode('settings') end },
    { refreshing and 'Refreshing\226\128\166' or 'Refresh now', function() menu_open = false; refresh_all(); refresh() end },
    { 'Mark shown as read', function() menu_open = false; mark_all_read(); refresh() end },
  }
  if PIC.weather_set() then
    table.insert(entries, 3, { 'Refresh weather', function() menu_open = false; PIC.refresh_weather(); refresh() end })
  end
  if PIC.can_rotate() then
    entries[#entries + 1] = { cfg.screen == 'landscape' and 'Portrait view' or 'Landscape view',
      function() menu_open = false; PIC.toggle_screen() end }
  end
  entries[#entries + 1] = { 'Close the app', function() menu_open = false; PIC.quit() end }
  local MENU_X = W - 260
  local y = TOP_H - 4
  local h = #entries * MENU_RH + 8
  g:rect(MENU_X, y, MENU_W, h, { fill = true, color = 0 })
  g:rect(MENU_X, y, MENU_W, h, { line_width = 3, radius = 8 })
  for k, e in ipairs(entries) do
    local ry = y + 4 + (k - 1) * MENU_RH
    g:text(MENU_X + 18, ry + 17, e[1], { font = FM })
    if k < #entries then g:line(MENU_X + 10, ry + MENU_RH, MENU_X + MENU_W - 10, ry + MENU_RH) end
    hit(MENU_X, ry, MENU_W, MENU_RH, e[2])
  end
end

local MODAL_RH = 56
local function draw_modal(g)
  hits = {}
  hit(0, 0, W, H, close_modal)
  local per = math.max(3, math.min(9, (H - 190) // MODAL_RH))
  -- buttons: the popup stays between the header and the bottom bar (which shows its buttons)
  if PIC.btn then per = math.max(2, math.min(9, (NAV_Y - TOP_H - 70) // MODAL_RH - 1)) end
  local rows = modal.rows
  local np = math.max(1, (#rows + per - 1) // per)
  local shown = {}
  for k = (modal.page - 1) * per + 1, math.min(#rows, modal.page * per) do shown[#shown + 1] = rows[k] end
  if np > 1 then shown[#shown + 1] = { label = 'More\226\128\166 (' .. modal.page .. '/' .. np .. ')', on = function() modal.page = modal.page % np + 1; refresh() end } end
  -- buttons: a cursor on one row, and a line saying which button does what
  modal.shown = shown
  PIC.mcur = math.max(1, math.min(PIC.mcur or 1, #shown))
  local legend = 0   -- (buttons: the bottom bar says what each button does in the popup)
  local tl = wrap(modal.title or '', FM, W - 100, true, 2)
  local h = 20 + #tl * 26 + 10 + #shown * MODAL_RH + 14 + legend
  local x, w = 24, W - 48
  local y = math.max(TOP_H, (H - h) // 2)
  if PIC.btn then y = TOP_H + math.max(0, (NAV_Y - TOP_H - h) // 2) end
  g:rect(x, y, w, h, { fill = true, color = 0 })
  g:rect(x, y, w, h, { line_width = 3, radius = 10 })
  local ty = y + 18
  for _, l in ipairs(tl) do g:text(x + 20, ty, l, { font = FM, bold = true }); ty = ty + 26 end
  ty = ty + 10
  for k, r in ipairs(shown) do
    g:line(x + 12, ty, x + w - 12, ty)
    if PIC.btn and k == PIC.mcur then g:rect(x + 8, ty + 4, w - 16, MODAL_RH - 8, { radius = 6, line_width = 4 }) end
    local tx = x + 20
    if r.checked ~= nil then check(g, tx, ty + 16, r.checked); tx = tx + 36 end
    g:text(tx, ty + 16, ellipsize(FM, r.label, x + w - 20 - tx), { font = FM, bold = PIC.btn and k == PIC.mcur })
    hit(x, ty, w, MODAL_RH, r.on)
    ty = ty + MODAL_RH
  end
  if legend > 0 then
    g:text(x + w // 2, ty + 8, 'Left / Right move  \194\183  OK choose  \194\183  Back close', { font = FS, align = 'center' })
  end
end

local function draw_qr(g)
  hits = {}
  hit(0, 0, W, H, function() if qr and qr.img then pcall(function() qr.img:release() end) end; qr = nil; refresh() end)
  local bh = math.min(560, H - 40)
  local by = (H - bh) // 2
  g:rect(20, by, W - 40, bh, { fill = true, color = 0 })
  g:rect(20, by, W - 40, bh, { line_width = 3, radius = 10 })
  g:text(W // 2, by + 20, 'Open on your phone', { font = FM, bold = true, align = 'center' })
  local y = by + 60
  if qr.img then
    local iw = tonumber(qr.img.width) or 33
    local k = math.max(1, math.min(320, bh - 180) // iw)
    g:image(qr.img, (W - iw * k) // 2, y, { w = iw * k, h = iw * k })
    y = y + iw * k + 16
  end
  local nl = math.max(1, math.min(5, (by + bh - 50 - y) // 20))
  for _, l in ipairs(wrap(qr.link, FS, W - 80, false, nl)) do g:text(40, y, l, { font = FS }); y = y + 20 end
  g:text(W // 2, by + bh - 40, 'Tap to close', { font = FS, align = 'center' })
end

------------------------------------------------------------------ callbacks

local function init_state()
  if type(ctx.state) ~= 'table' then ctx.state = {} end
  st = ctx.state
  local f = type(st.flt) == 'table' and st.flt or {}
  st.flt = { cat = f.cat or 'all', src = f.src or 'all', date = f.date or 'any', read = f.read or 'all', fav = f.fav == true, pin = f.pin == true, arch = f.arch == true }
  st.page = tonumber(st.page) or 1
  st.last = tonumber(st.last) or 0
  st.seed = tonumber(st.seed) or 0
  st.missed = tonumber(st.missed)
end

-- a refresh is due now: its time has come, or a missed one waits for the charger that is now in
local function stale()
  local due = PIC.due()
  if due and now() >= due then return true end
  return st.missed ~= nil and cfg.retry_chg == true and PIC.charging()
end

function on_load(c)
  local ok, e = pcall(function()
    FS, FM, FL = font('small'), font('medium'), font('large')
    init_state()
    load_all()
    if cfg.screen ~= 'landscape' then cfg.screen = 'portrait' end
    if not PIC.ORDER_SUB[cfg.order] then cfg.order = 'mix' end
    if not PIC.OFFLINE_SUB[cfg.offline] then cfg.offline = 'all' end
    if not PIC.KEY_ORDER_KEYS[cfg.key_order] then cfg.key_order = 'back-ok-nav' end
    PIC.detect()                        -- touch or buttons (before any layout: it decides the zoom row)
    PIC.apply_font()
    PIC.apply_screen()
    paginate()
    snippets_for_lock()
    if #items == 0 or stale() then
      pcall(function() ctx:after(400, refresh_all) end)
    else
      schedule_refresh()
      if PIC.weather_due() then pcall(function() ctx:after(400, function() fetch_weather(refresh) end) end) end
    end
    PIC.watch_charger()
  end)
  if not ok then last_err = e end
end

function on_resume(c)
  pcall(function()
    if cfg and stale() then refresh_all()
    else
      schedule_refresh()
      if cfg and PIC.weather_due() then fetch_weather(refresh) end
    end
    PIC.watch_charger()
  end)
  refresh()
end

function on_draw(c, g)
  if not g then return end
  PIC.front = true                      -- downloads asked for while drawing are for the screen
  local ok, e = pcall(function()
    g:clear(0)
    hits = {}
    if cfg then PIC.sync_screen() end   -- lay out for the screen as it is (after a turn)
    -- pictures that this frame may draw stay decoded; the others are freed
    local keep = {}
    if mode == 'main' and pages[st.page] and pages[st.page].big then keep[pages[st.page][1].id] = true end
    -- an article keeps its picture, or while zoomed only the zoomed one (they are large)
    if mode == 'article' and art then
      if art.zoom then keep[art.it.id .. '-' .. PIC.zspec(art.it, art.zoom, art.zs)] = true else keep[art.it.id] = true end
    end
    release_except(keep)
    if mode ~= 'main' and mode ~= 'article' then scrub = false end
    if not cfg then error(last_err or 'not loaded') end
    if PIC.tin then PIC.draw_tin(g)
    elseif mode == 'main' then draw_main(g)
    elseif mode == 'article' and art then draw_article(g)
    elseif mode == 'keytest' then PIC.draw_keytest(g)
    else
      local title, rows, back, footer, plus = settings_rows()
      if title then draw_rows(g, title, rows, back, footer, plus) else mode = 'main'; draw_main(g) end
    end
    if PIC.tin then -- the form covers everything
    elseif menu_open and mode == 'main' then draw_menu(g) end
    if modal and not PIC.tin then draw_modal(g); if PIC.btn then PIC.btn_bar_modal(g) end end
    if qr and not PIC.tin then draw_qr(g) end
    if last_err then g:text(10, NAV_Y - 22, 'err: ' .. clean(tostring(last_err)):sub(1, 60), { font = FS }) end
  end)
  PIC.front = false
  if not ok then
    pcall(function()
      g:clear(0)
      local y = 200
      for _, l in ipairs(wrap('Error: ' .. clean(tostring(e)), FS or font('small'), W - 40)) do g:text(20, y, l, { font = FS }); y = y + 22 end
    end)
  end
end

local last_key, last_key_ms
local function key_ok(ev)
  if ev.phase == 'up' or ev.phase == 'release' then return false end
  local t = tonumber(ev.time_ms) or 0
  if last_key == ev.key and last_key_ms and t - last_key_ms >= 0 and t - last_key_ms < 250 then return false end
  last_key, last_key_ms = ev.key, t
  return true
end

local function turn(d)
  if mode == 'main' then
    local np = st.page + d
    if np >= 1 and np <= #pages then st.page = np end
  elseif mode == 'article' and art and art.zoom then
    PIC.zstep(d)                       -- the zoomed picture, in reading order
  elseif mode == 'article' and art then
    local np = art.page + d
    if np >= 1 and np <= #art.pages then art.page = np
    elseif d < 0 and np < 1 then close_article() end
  else
    rows_page = math.max(1, rows_page + d)
  end
  refresh()
end

local function back()
  if qr then if qr.img then pcall(function() qr.img:release() end) end; qr = nil; refresh(); return true end
  if modal then close_modal(); return true end
  if scrub then scrub = false; refresh(); return true end
  if menu_open then menu_open = false; refresh(); return true end
  if mode == 'article' then close_article(); return true end
  if mode == 'sources' or mode == 'lock' or mode == 'storage' or mode == 'refresh' or mode == 'controls' then goto_mode('settings'); return true end
  if mode == 'keytest' then goto_mode('controls'); return true end
  if mode == 'catalog' then goto_mode('sources'); return true end
  if mode == 'catsec' then goto_mode('catalog'); return true end
  if mode == 'catgrp' then goto_mode('catsec'); return true end
  if mode == 'settings' or mode == 'filter' then goto_mode('main'); return true end
  return false
end
PIC.back = back

------------------------------------------------------------------ buttons mode
-- For readers without a touchscreen (the X4 "Classic") or by choice (Settings -> Controls). Four
-- buttons do everything: Left / Right move (the selected card, the row cursor, the article's
-- pages), OK opens or chooses, Back opens the menu, which holds the rest. The bottom bar becomes
-- a legend of the four buttons. Up / Down (side buttons, where there are any) turn pages.
-- A comic opens as its picture fitted to the width on a screen turned to suit its shape.

-- touch or buttons: device.json in storage (left by the harness to emulate another reader; real
-- readers never have it), else the firmware's pointer flag, else the model name
function PIC.detect()
  local ov = jload('device.json')
  local model, touch = ov and ov.model, ov and ov.touch
  if model == nil then pcall(function() model = ctx.device.model end) end
  if touch == nil then
    local ok, p = pcall(function() return ctx.input.pointer end)
    if ok and p ~= nil then touch = p == true end
  end
  if touch == nil then touch = not (type(model) == 'string' and model:lower() == 'x4') end
  PIC.model, PIC.touch, PIC.forced = tostring(model or '?'), touch ~= false, ov ~= nil
  local c = cfg.controls or 'auto'
  PIC.btn = c == 'buttons' or (c == 'auto' and not PIC.touch)
end

-- after Settings -> Controls changed: the zoom row comes or goes, so the article is laid out again
function PIC.set_controls()
  PIC.detect()
  wrapc = {}
  PIC.relayout_keep()
  refresh()
end

-- the bottom bar as a legend: acts = four { key, label, action } (left, right, ok, back); a tap on
-- a slot does the same (for touch readers set to buttons)
-- the physical order of the four buttons, left to right (Settings -> Controls -> Button order);
-- each slot of the bar sits above its button
PIC.KEY_ORDERS = { { 'back-ok-nav', 'Back, OK, Previous, Next' }, { 'nav-ok-back', 'Previous, Next, OK, Back' } }
PIC.KEY_ORDER_KEYS = { ['back-ok-nav'] = { 'back', 'ok', 'left', 'right' }, ['nav-ok-back'] = { 'left', 'right', 'ok', 'back' } }

-- an upright triangle (dir -1 up, 1 down), as arrow() draws the sideways ones
function PIC.varrow(g, cx, cy, dir)
  local s = 12
  local pts = dir < 0 and { cx - s, cy + s // 2, cx, cy - s // 2, cx + s, cy + s // 2 }
    or { cx - s, cy - s // 2, cx, cy + s // 2, cx + s, cy - s // 2 }
  g:polygon(pts, { fill = true })
end

-- the bottom bar as a legend: acts = { key, label, action [, 'up' / 'down'] } for left, right, ok
-- and back, placed in the buttons' physical order; Left / Right show as ▲ / ▼ where they move up
-- and down a list. A tap on a slot does the same (for touch readers set to buttons).
function PIC.btn_bar(g, acts)
  g:rect(0, NAV_Y, W, H - NAV_Y, { fill = true, color = 0 })   -- also drawn over a popup's screen
  g:line(0, NAV_Y, W, NAV_Y, { line_width = 2 })
  local by = {}
  for _, a in ipairs(acts) do by[a[1]] = a end
  local order = PIC.KEY_ORDER_KEYS[cfg.key_order] or PIC.KEY_ORDER_KEYS['back-ok-nav']
  local sw = W // 4
  for k, key in ipairs(order) do
    local a = by[key]
    local x0 = (k - 1) * sw
    if k > 1 then g:line(x0, NAV_Y + 10, x0, H - 10) end
    if a then
      local cx = x0 + sw // 2
      if a[4] == 'up' then PIC.varrow(g, cx, NAV_Y + 26, -1)
      elseif a[4] == 'down' then PIC.varrow(g, cx, NAV_Y + 26, 1)
      elseif key == 'left' then arrow(g, cx, NAV_Y + 26, -1, true)
      elseif key == 'right' then arrow(g, cx, NAV_Y + 26, 1, true)
      else g:text(cx, NAV_Y + 13, key == 'ok' and 'OK' or 'Back', { font = FM, bold = true, align = 'center' }) end
      g:text(cx, NAV_Y + 46, a[2], { font = FS, align = 'center' })
      hit(x0, NAV_Y, sw, H - NAV_Y, a[3])
    end
  end
end

-- the bar while a popup is open: Left / Right walk its rows
function PIC.btn_bar_modal(g)
  local function go(d) PIC.btn_key(d) end
  PIC.btn_bar(g, { { 'left', 'Up', function() go('left') end, 'up' }, { 'right', 'Down', function() go('right') end, 'down' },
    { 'ok', 'Choose', function() go('ok') end }, { 'back', 'Close', function() go('back') end } })
end

-- the selected card moves through the page, then on to the next / previous page
function PIC.sel_move(d)
  local page = pages[st.page]
  if not page then return end
  local s = (PIC.sel or 1) + d
  if s > #page then
    if st.page < #pages then st.page = st.page + 1; s = 1 else s = #page end
  elseif s < 1 then
    if st.page > 1 then st.page = st.page - 1; s = #pages[st.page] else s = 1 end
  end
  PIC.sel = s
  refresh()
end

-- close the app, after a Yes in the firmware's dialog (its buttons answer to Left / Right / OK)
function PIC.quit()
  local function leave()
    pcall(function() ctx:save_state() end)
    local ok = pcall(function() ctx:quit() end)
    if not ok then toast('Use the Home button to leave') end
    refresh()
  end
  local ok = pcall(function()
    ctx.dialog:confirm({ title = 'Close Ink News?', text = 'Your news stays saved for next time.' },
      function(c, yes) if yes then leave() end end)
  end)
  if not ok then leave() end
end

-- the list's menu (Back): everything the touch screen's buttons and bar do
function PIC.menu_main()
  local it = PIC.selid and by_id[PIC.selid]
  local function act(fn) return function() close_modal(); fn(); refresh() end end
  local rows = {
    { label = refreshing and 'Refreshing\226\128\166' or 'Refresh now', on = act(refresh_all) },
    { label = 'Filter' .. (filter_active(st.flt) and ' (on)' or ''), on = act(function() goto_mode('filter') end) },
  }
  if PIC.weather_set() then table.insert(rows, 2, { label = 'Refresh weather', on = act(PIC.refresh_weather) }) end
  if it then
    rows[#rows + 1] = { label = flags.fav[it.id] and 'Unfavourite the selected card' or 'Favourite the selected card',
      on = act(function() toggle_fav(it) end) }
    rows[#rows + 1] = { label = flags.pin[it.id] and 'Unpin the selected card' or 'Pin the selected card',
      on = act(function() toggle_pin(it) end) }
  end
  rows[#rows + 1] = { label = 'Mark shown as read', on = act(mark_all_read) }
  if PIC.can_rotate() then
    rows[#rows + 1] = { label = cfg.screen == 'landscape' and 'Portrait view' or 'Landscape view', on = act(PIC.toggle_screen) }
  end
  rows[#rows + 1] = { label = 'Settings', on = act(function() goto_mode('settings') end) }
  rows[#rows + 1] = { label = 'Close the app', on = act(PIC.quit) }
  open_modal('Menu', rows)
end

-- the article's menu (Back)
function PIC.menu_article(it)
  local function act(fn) return function() close_modal(); fn(); refresh() end end
  local archived = flags.arch[it.id] ~= nil
  local rows = {
    { label = flags.fav[it.id] and 'Unfavourite' or 'Favourite', on = act(function() toggle_fav(it) end) },
    { label = flags.pin[it.id] and 'Unpin' or 'Pin (keep for later)', on = act(function() toggle_pin(it) end) },
    { label = archived and 'Unarchive' or 'Archive (hide from the list)', on = act(function()
        flags.arch[it.id] = (not archived) and now() or nil
        save_flags()
        toast(archived and 'Back in the list' or 'Archived')
        close_article()
      end) },
    { label = 'Link (QR code for your phone)', on = act(function() show_qr(it.l) end) },
  }
  if PIC.can_rotate() then
    rows[#rows + 1] = { label = cfg.screen == 'landscape' and 'Portrait view' or 'Landscape view', on = act(PIC.toggle_screen) }
  end
  rows[#rows + 1] = { label = 'Back to the list', on = act(close_article) }
  open_modal('Article', rows)
end

-- one button press in buttons mode (already past key_ok)
function PIC.btn_key(k)
  if qr then if qr.img then pcall(function() qr.img:release() end) end; qr = nil; refresh(); return true end
  local fwd, bwd = k == 'right' or k == 'down', k == 'left' or k == 'up'
  if modal then
    local n = math.max(1, #(modal.shown or {}))
    if fwd then PIC.mcur = (PIC.mcur or 1) % n + 1
    elseif bwd then PIC.mcur = ((PIC.mcur or 1) - 2) % n + 1
    elseif k == 'ok' then local r = modal.shown and modal.shown[PIC.mcur]; if r and r.on then r.on() end
    elseif k == 'back' then close_modal() end
    refresh()
    return true
  end
  if mode == 'main' then
    if k == 'left' then PIC.sel_move(-1)
    elseif k == 'right' then PIC.sel_move(1)
    elseif k == 'up' or k == 'down' then turn(k == 'down' and 1 or -1); PIC.sel = 1
    elseif k == 'ok' then local it = PIC.selid and by_id[PIC.selid]; if it then open_article(it) end
    elseif k == 'back' then PIC.menu_main() end
  elseif mode == 'article' and art then
    if fwd or bwd then
      local d = fwd and 1 or -1
      if art.zoom then PIC.zstep(d) else art.page = math.max(1, math.min(#art.pages, art.page + d)) end
    elseif k == 'ok' then close_article()
    elseif k == 'back' then PIC.menu_article(art.it) end
  else
    if bwd then PIC.rmove(-1)
    elseif fwd then PIC.rmove(1)
    elseif k == 'ok' then local r = PIC.rshown and PIC.rshown[PIC.rcur]; if r then r.on() end
    elseif k == 'back' then back() end
  end
  refresh()
  return true
end

------------------------------------------------------------------ text entry with four buttons
-- The X4 Classic has no touchscreen for the firmware's keyboard, so in buttons mode a text is
-- entered on a character wheel: Left / Right step through the characters, a long press on them
-- switches the set (abc, ABC, 123, symbols, accents), OK adds the character, Back deletes the
-- last one; a long OK finishes, a long Back cancels. PIC.ask_text is a drop-in for
-- ctx.input:text (same options and callback; nothing is called on a cancel).
PIC.TIN_SETS = {
  { name = 'abc', chars = ' abcdefghijklmnopqrstuvwxyz' },
  { name = 'ABC', chars = ' ABCDEFGHIJKLMNOPQRSTUVWXYZ' },
  { name = '123', chars = ' 0123456789.,:-+/' },
  { name = '#+=', chars = ' ./:-_?=&%#@~+!\'"()*,;$[]<>' },
  { name = '\195\160\195\169\195\188', chars = ' \195\161\195\160\195\162\195\164\195\163\195\165\195\167\195\169\195\168\195\170\195\171\195\173\195\172\195\174\195\175\195\177\195\179\195\178\195\180\195\182\195\181\197\145\195\184\195\186\195\185\195\187\195\188\197\177\195\159\195\189' },
}
function PIC.tin_init()
  for _, s in ipairs(PIC.TIN_SETS) do
    s.list = {}
    for ch in s.chars:gmatch(utf8.charpattern) do s.list[#s.list + 1] = ch end
  end
end
PIC.tin_init()
PIC.TIN_LONG_MS = 600
PIC.TIN_MAX = 300

-- set: the character set shown first (index in PIC.TIN_SETS)
function PIC.ask_text(opts, cb, set)
  if not PIC.btn then return ctx.input:text(opts, cb) end
  PIC.tin = { title = tostring(opts and opts.title or 'Text'), text = clean(opts and opts.text or ''), cb = cb,
    set = PIC.TIN_SETS[set or 0] and set or 1, idx = { 2, 2, 2, 2, 2 } }
  refresh()
  return true
end

function PIC.tin_close(done)
  local t = PIC.tin
  if not t then return end
  pcall(function() if t.timer then t.timer:cancel() end end)
  PIC.tin = nil
  refresh()
  if done and t.cb then
    local ok, e = pcall(t.cb, nil, t.text)
    if not ok then last_err = e end
  end
end

-- one press, after it is known to be short or long
function PIC.tin_act(k, long)
  local t = PIC.tin
  if not t then return end
  local set = PIC.TIN_SETS[t.set]
  if k == 'left' or k == 'right' or k == 'up' or k == 'down' then
    local d = (k == 'right' or k == 'down') and 1 or -1
    if long then t.set = (t.set - 1 + d) % #PIC.TIN_SETS + 1
    else t.idx[t.set] = (t.idx[t.set] - 1 + d) % #set.list + 1 end
  elseif k == 'ok' then
    if long then PIC.tin_close(true); return end
    if utf8.len(t.text) < PIC.TIN_MAX then t.text = t.text .. set.list[t.idx[t.set]] end
  elseif k == 'back' then
    if long then PIC.tin_close(false); return end
    t.text = t.text:gsub(utf8.charpattern .. '$', '')
  end
  refresh()
end

-- a key event while the form is open: down arms a timer, up before it fires is a short press;
-- the timer firing (or a repeat after the threshold) is a long one. Events without a phase are short.
function PIC.tin_key(ev)
  local t = PIC.tin
  local k, ph = ev.key, ev.phase
  if k ~= 'left' and k ~= 'right' and k ~= 'up' and k ~= 'down' and k ~= 'ok' and k ~= 'back' then return false end
  local tm = tonumber(ev.time_ms) or 0
  if ph == nil or ph == '' or ph == 'press' then PIC.tin_act(k, false); return true end
  if ph == 'down' then
    if t.down and t.down.key == k then return true end      -- the same press sent again
    pcall(function() if t.timer then t.timer:cancel() end end)
    local d = { key = k, t = tm }
    t.down = d
    local ok, h = pcall(function()
      return ctx:after(PIC.TIN_LONG_MS, function()
        if PIC.tin == t and t.down == d and not d.long then d.long = true; PIC.tin_act(k, true) end
      end)
    end)
    t.timer = ok and h or nil
  elseif ph == 'repeat' or ph == 'hold' then
    local d = t.down
    if d and d.key == k and not d.long and tm - d.t >= PIC.TIN_LONG_MS then d.long = true; PIC.tin_act(k, true) end
  elseif ph == 'up' or ph == 'release' then
    local d = t.down
    if d and d.key == k then
      t.down = nil
      pcall(function() if t.timer then t.timer:cancel() end end)
      t.timer = nil
      if not d.long then PIC.tin_act(k, false) end
    end
  end
  return true
end

-- width of one character in a font (cached)
PIC.cw = setmetatable({}, { __mode = 'k' })
function PIC.char_w(f, ch)
  local c = PIC.cw[f]
  if not c then c = {}; PIC.cw[f] = c end
  if not c[ch] then c[ch] = mw(f, ch) end
  return c[ch]
end

-- the visible-space mark: a bracket open at the top
function PIC.space_mark(g, cx, cy, s)
  g:polyline({ cx - s, cy - s // 2, cx - s, cy + s // 2, cx + s, cy + s // 2, cx + s, cy - s // 2 }, { line_width = 2 })
end

function PIC.draw_tin(g)
  local t = PIC.tin
  -- the title across the whole header: the large font if it fits, else the medium one
  if mw(FL, t.title, true) <= W - 32 then g:text(16, 18, t.title, { font = FL, bold = true })
  else g:text(16, 24, ellipsize(FM, t.title, W - 32, true), { font = FM, bold = true }) end
  g:line(0, TOP_H, W, TOP_H, { line_width = 2 })
  -- the text, broken by characters (spaces kept), the cursor after the last one
  local fx, fy, fw = 16, CY + 8, W - 32
  local inner = fw - 24
  local lines, cur, cw = {}, {}, 0
  for ch in t.text:gmatch(utf8.charpattern) do
    local w = PIC.char_w(FM, ch)
    if cw + w > inner and #cur > 0 then lines[#lines + 1] = table.concat(cur); cur, cw = {}, 0 end
    cur[#cur + 1] = ch; cw = cw + w
  end
  if cw + 4 > inner then lines[#lines + 1] = table.concat(cur); cur, cw = {}, 0 end
  lines[#lines + 1] = table.concat(cur)
  local LH, NL = 30, 5
  local first = math.max(1, #lines - NL + 1)
  local fh = NL * LH + 20
  g:rect(fx, fy, fw, fh, { line_width = 2 })
  local y = fy + 10
  for k = first, #lines do
    if lines[k] ~= '' then g:text(fx + 12, y, lines[k], { font = FM }) end
    y = y + LH
  end
  g:rect(fx + 12 + cw + 1, y - LH, 3, 26, { fill = true })
  g:text(fx + fw, fy + fh + 4, utf8.len(t.text) .. ' / ' .. PIC.TIN_MAX, { font = FS, align = 'right' })
  -- the sets, the current one framed
  local sy = fy + fh + 34
  local sw = math.min(88, (W - 32) // #PIC.TIN_SETS)
  local sx = (W - sw * #PIC.TIN_SETS) // 2
  for k, s in ipairs(PIC.TIN_SETS) do
    local x = sx + (k - 1) * sw
    if k == t.set then
      g:rect(x + 2, sy, sw - 4, 34, { fill = true })
      g:text(x + sw // 2, sy + 5, s.name, { font = FM, bold = true, align = 'center', color = 0 })
    else
      g:text(x + sw // 2, sy + 5, s.name, { font = FM, align = 'center' })
    end
  end
  -- the wheel: the chosen character framed in the middle, its neighbours either side
  local set = PIC.TIN_SETS[t.set]
  local n = #set.list
  local wy, cx = sy + 70, W // 2
  local step = 54
  local side = math.min((W // 2 - 40) // step, (n - 1) // 2)
  for d = -side, side do
    local ch = set.list[(t.idx[t.set] - 1 + d) % n + 1]
    local x = cx + d * step
    if d == 0 then
      g:rect(x - 32, wy - 8, 64, 76, { line_width = 3 })
      if ch == ' ' then PIC.space_mark(g, x, wy + 34, 14)
      else g:text(x, wy + 12, ch, { font = FL, bold = true, align = 'center' }) end
    else
      if ch == ' ' then PIC.space_mark(g, x, wy + 34, 9)
      else g:text(x, wy + 20, ch, { font = FM, align = 'center' }) end
    end
  end
  -- how it works
  local hy = wy + 100
  local help = { 'Left / Right: previous / next character', 'Hold Left / Right: abc, ABC, 123, symbols, accents',
    'OK: add the character    Hold OK: done', 'Back: delete    Hold Back: cancel' }
  for _, l in ipairs(help) do
    if hy + 22 > NAV_Y - 4 then break end
    g:text(W // 2, hy, ellipsize(FS, l, W - 24), { font = FS, align = 'center' }); hy = hy + 24
  end
  PIC.btn_bar(g, { { 'left', 'Previous', function() PIC.tin_act('left', false) end },
    { 'right', 'Next', function() PIC.tin_act('right', false) end },
    { 'ok', 'Add', function() PIC.tin_act('ok', false) end },
    { 'back', 'Delete', function() PIC.tin_act('back', false) end } })
end

-- Settings -> Controls -> Button test: every input event as it arrives, for bug reports from
-- readers we have not seen. Back twice in a row leaves (a tap on Back too).
PIC.klog = {}
function PIC.key_log(ev)
  local parts = {}
  pcall(function()
    for k, v in pairs(ev) do if type(v) ~= 'table' and type(v) ~= 'function' then parts[#parts + 1] = tostring(k) .. '=' .. tostring(v) end end
  end)
  table.sort(parts)
  table.insert(PIC.klog, 1, table.concat(parts, ' '))
  while #PIC.klog > 14 do table.remove(PIC.klog) end
  if ev.type == 'key' and ev.phase ~= 'up' and ev.phase ~= 'release' then
    if ev.key == 'back' then PIC.kback = (PIC.kback or 0) + 1 else PIC.kback = 0 end
    if PIC.kback >= 2 then PIC.kback = 0; goto_mode('controls') end
  elseif ev.type == 'pointer' and ev.phase == 'up' and (ev.y or 999) < TOP_H and (ev.x or 999) < 120 then
    goto_mode('controls')
  end
  refresh()
end

function PIC.draw_keytest(g)
  header(g, 'Button test', nil, function() goto_mode('controls') end)
  local y = CY
  for _, l in ipairs(wrap('Press each button. What it sends is listed here, newest first. Back twice in a row leaves.', FS, W - 32)) do
    g:text(16, y, l, { font = FS }); y = y + 20
  end
  y = y + 4
  local info = 'model ' .. PIC.model .. ' \194\183 touchscreen ' .. (PIC.touch and 'yes' or 'no')
    .. (PIC.forced and ' (emulated)' or '') .. ' \194\183 controls ' .. (PIC.btn and 'buttons' or 'touch')
  for _, l in ipairs(wrap(info, FS, W - 32, true)) do g:text(16, y, l, { font = FS, bold = true }); y = y + 20 end
  y = y + 10
  for _, l in ipairs(PIC.klog) do
    if y > H - 30 then break end
    for _, w2 in ipairs(wrap(l, FS, W - 32, false, 2)) do g:text(16, y, w2, { font = FS }); y = y + 20 end
    y = y + 4
  end
end

function on_input(c, ev)
  if type(ev) ~= 'table' then return false end
  local ok, handled = pcall(function()
    if mode == 'keytest' then PIC.key_log(ev); return true end
    if PIC.tin then
      if ev.type == 'key' then return PIC.tin_key(ev) end
      if ev.type == 'pointer' and ev.phase == 'up' and (ev.gesture or 'tap') == 'tap' then
        local x, y = ev.x or 0, ev.y or 0
        for k = #hits, 1, -1 do
          local h = hits[k]
          if x >= h[1] and x < h[1] + h[3] and y >= h[2] and y < h[2] + h[4] then h[5](); break end
        end
      end
      return true
    end
    if PIC.btn and ev.type == 'key' then
      if not key_ok(ev) then return true end
      return PIC.btn_key(ev.key)
    end
    -- the screen turned since the last frame: the taps' targets (hits) belong to the old layout
    if cfg and PIC.sync_screen() then refresh(); return true end
    if scrub and ev.type == 'pointer' and cur_pager then
      local x, y = ev.x or 0, ev.y or 0
      local dx, dy = ev.down_x or x, ev.down_y or y
      local on_bar = function(py) return py >= SB.ty - 34 and py < SB.y + SB.h and x >= SB.x and x < SB.x + SB.w end
      -- a stroke that started on the bar scrubs, wherever the finger goes
      if on_bar(dy) or (ev.phase == 'down' and on_bar(y)) then
        local n = scrub_page(x, cur_pager)
        if n ~= cur_pager.page then cur_pager.jump(n) end
        if ev.phase == 'up' then scrub = false; refresh() end
        return true
      end
      if ev.phase == 'up' then
        local in_panel = y >= SB.y and y < SB.y + SB.h
        local on_number = y >= NAV_Y and x >= 2 * (W // 5) and x < 3 * (W // 5)
        if not in_panel and not on_number then scrub = false; refresh(); return true end
      elseif ev.phase ~= 'up' then
        return true
      end
    end
    if ev.type == 'pointer' and ev.phase == 'up' then
      pcall(function() ctx.net:keep_wifi(300000) end)
      local g = ev.gesture or 'tap'
      -- a drag that starts on a zoomed picture moves the picture instead of turning a page
      if g ~= 'tap' and g ~= 'long' and not modal and not qr and PIC.zpan(ev) then return true end
      if g == 'swipe_left' or g == 'swipe_up' then if not modal and not qr and not menu_open then turn(1) end; return true end
      if g == 'swipe_right' or g == 'swipe_down' then if not modal and not qr and not menu_open then turn(-1) end; return true end
      if g ~= 'tap' and g ~= 'long' then return true end
      local x, y = ev.x or 0, ev.y or 0
      for k = #hits, 1, -1 do
        local h = hits[k]
        if x >= h[1] and x < h[1] + h[3] and y >= h[2] and y < h[2] + h[4] then h[5](); return true end
      end
      return true
    end
    if ev.type == 'key' then
      local k = ev.key
      -- Back: handled only while something can be closed. When nothing can, every phase of the
      -- press (the reader also sends the release) answers false, so the firmware offers to leave.
      if k == 'back' then
        if not key_ok(ev) then return PIC.back_used == true end
        PIC.back_used = back()
        return PIC.back_used
      end
      -- home and any other system key stay with the firmware
      if k ~= 'up' and k ~= 'down' and k ~= 'left' and k ~= 'right' and k ~= 'ok' then return false end
      if not key_ok(ev) then return true end
      if modal or qr then return true end
      if k == 'down' or k == 'right' then turn(1); return true end
      if k == 'up' or k == 'left' then turn(-1); return true end
      return true
    end
    return false
  end)
  if not ok then last_err = handled; refresh(); return true end
  return handled
end

function on_leave(c)
  pcall(function() if refresh_timer then refresh_timer:cancel() end end)
  pcall(function() if PIC.chg_timer then PIC.chg_timer:cancel() end end)
  pcall(function() ctx.net:keep_wifi(1) end)
  release_except({})
  pcall(function() ctx:save_state() end)
end
