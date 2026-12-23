-- Project Gutenberg reader for XTOS Licorice (Xteink X4 Pro).
-- Browse/search public-domain books via the Gutendex API
-- (gutendex.com) and download the EPUB from gutenberg.org to
-- read in the regular reader. English, public-domain only
-- (copyright=false), EPUB format only.
--
-- UI and memory discipline follow the J-Novel Club / Wandering
-- Inn InkApps (same author): thin-line bottom nav, centered
-- pagination, status popup, fat-thumb targets, swipe/side-button
-- paging, swipe-up from the bottom strip returns from a
-- sub-screen. One Gutendex page (32 books, ~58KB) is held at a
-- time, stripped to the fields shown; paging past it fetches
-- the next API page. EPUBs stream to a temp file (following
-- gutenberg.org's redirect by hand -- the host does not), then
-- copy to the chosen folder in slices.

local W, H = 480, 800     -- portrait default; sync_screen() reads the real size
local SIDE = 24
local BTN_H = 76
local BTN_Y = H - BTN_H - 8
local C = {
  VERSION = '0.1.2',  -- single source; manifest.json must match
  POPUP_PAD = 24,
  FOLDERS = { 'Downloads', 'Documents', 'Public' },  -- Books: unwritable
  PAGE_H = 42,
  ROW_H = 78,         -- fixed two-line row, fat-thumb height
  ICON_LW = 4,
  RULE_LW = 2,
  HEAD_LW = 3,
  SKELETON_COLOR = 6,
  PAGE_LW = 2,
  PAGE_GAP = 28,
  PAGE_DOUBLE_DX = 8,
  HEAD_ICON_DX = 56,
  HEAD_BACK_DX = 56,
  HEAD_BACK_W = 92,
  STATUS_MS = 20000,
  NOTICE_MS = 5000,
  CONTENT_GAP = 8,
  CHUNK = 32768,      -- temp-file copy chunk while saving an EPUB
  -- Range part size for EPUBs too big for one save-to-file
  -- request. The firmware cap is somewhere <=13.6MB (on-device
  -- limit_exceeded, Dec 23) and the community docdownloader
  -- app uses 8MB parts, so 4MB stays safely under any
  -- plausible cap while keeping request count low.
  RANGE_CHUNK = 4 * 1024 * 1024,
  TMP = 'gutenberg.tmp',
  TMPCHUNK = 'gutenberg-part.tmp',
  API_PER = 32,       -- Gutendex page size
}
local UI = { folder = 'Downloads', gen = 0, downloaded = {} }
local F = {}
local PAGE_Y = BTN_Y - C.PAGE_H
local API = 'https://gutendex.com/books/'
local UA = 'Mozilla/5.0 (Xteink Gutenberg mini app)'

local TOPICS = {
  { 'Children', 'children' },
  { 'Adventure', 'adventure' },
  { 'Science Fiction', 'science fiction' },
  { 'Fantasy', 'fantasy' },
  { 'Mystery', 'mystery' },
  { 'Romance', 'romance' },
  { 'Horror', 'horror' },
  { 'History', 'history' },
  { 'Philosophy', 'philosophy' },
  { 'Poetry', 'poetry' },
  { 'Short Stories', 'short stories' },
  { 'Humor', 'humor' },
  { 'Biography', 'biography' },
  { 'Science', 'science' },
  { 'Travel', 'travel' },
  { 'Cooking', 'cooking' },
}

local screen = 'list'  -- list | topics | detail | done | settings
local status = nil
local busy = nil
local pending = nil
local buttons = {}
-- current book list: kind popular|search|topic, one API page held
local L = { kind = 'popular', label = 'Popular', q = nil,
  count = nil, api_page = 0, base = 1, items = {}, ui_page = 1 }
local topics_page = 1
local detail = nil       -- stripped book being shown
local done_msg = nil
local header_bottom      -- forward-declared

local function refresh() pcall(function() ctx:invalidate() end) end

local function short(s, n)
  s = tostring(s or ''):gsub('%s+', ' ')
  if #s > n then return s:sub(1, math.max(1, n - 1)) .. '~' end
  return s
end

F.gc = function() pcall(function() collectgarbage('collect') end) end
F.bump_gen = function()
  UI.gen = (UI.gen or 0) + 1
  UI.flash = nil
  return UI.gen
end

local function now_sec()
  local ok, t = pcall(function() return ctx.clock:now() end)
  if ok and type(t) == 'table' and tonumber(t.epoch_sec) then
    return math.floor(tonumber(t.epoch_sec))
  end
  return 0
end

local function url_encode(s)
  return (tostring(s):gsub('[^A-Za-z0-9%-%._~]', function(c)
    return string.format('%%%02X', c:byte())
  end))
end

local function commas(n)
  local s = tostring(math.floor(tonumber(n) or 0))
  local out = s:reverse():gsub('(%d%d%d)', '%1,'):reverse()
  return (out:gsub('^,', ''))
end
F.commas = commas

------------------------------------------------------------------ fonts/text
local function font(name)
  local ff = ctx.fonts
  return ff and ff[name] or nil
end

local measure_cache, measure_cache_n = {}, 0
F.clear_measure_cache = function() measure_cache, measure_cache_n = {}, 0 end
local function measure(name, s)
  if #s > 90 then
    local f = font(name)
    local ok, m = false, nil
    if f then ok, m = pcall(function() return f:measure(s) end) end
    return (ok and type(m) == 'number') and m
      or (#s * (name == 'small' and 9 or 11))
  end
  local key = name .. '\1' .. s
  local w = measure_cache[key]
  if w then return w end
  local f = font(name)
  local ok, m = false, nil
  if f then ok, m = pcall(function() return f:measure(s) end) end
  w = (ok and type(m) == 'number') and m or (#s * (name == 'small' and 9 or 11))
  if measure_cache_n >= 400 then F.clear_measure_cache() end
  measure_cache[key] = w
  measure_cache_n = measure_cache_n + 1
  return w
end

local function drop_last(s)
  return (s:gsub('[%z\1-\127\192-\255][\128-\191]*$', ''))
end

local function fit(s, name, maxw)
  s = tostring(s or ''):gsub('%s+', ' ')
  if measure(name, s) <= maxw then return s end
  while s ~= '' and measure(name, s .. '~') > maxw do s = drop_last(s) end
  return s .. '~'
end

local function line_height(name)
  local f = font(name)
  local ok, lh = false, nil
  if f then ok, lh = pcall(function() return f.line_height end) end
  if ok and tonumber(lh) then return tonumber(lh) end
  return name == 'large' and 38 or name == 'small' and 22 or 28
end

local function wrap_into(out, para, name, width)
  local line = ''
  for word in tostring(para or ''):gmatch('%S+') do
    if measure(name, word) > width then
      if line ~= '' then out[#out + 1] = line; line = '' end
      local piece = ''
      for ch in word:gmatch('[%z\1-\127\194-\244][\128-\191]*') do
        if piece ~= '' and measure(name, piece .. ch) > width then
          out[#out + 1] = piece; piece = ch
        else
          piece = piece .. ch
        end
      end
      line = piece
    elseif line == '' then
      line = word
    elseif measure(name, line .. ' ' .. word) <= width then
      line = line .. ' ' .. word
    else
      out[#out + 1] = line; line = word
    end
  end
  if line ~= '' then out[#out + 1] = line end
end

------------------------------------------------------------------ storage
local function store_read(name)
  local ok, s = pcall(function() return ctx.storage:read(name) end)
  if ok and type(s) == 'string' and s ~= '' then return s end
  return nil
end
local function store_write(name, s)
  pcall(function() ctx.storage:write(name, s) end)
end

F.valid_folder = function(name)
  for _, f in ipairs(C.FOLDERS) do if f == name then return true end end
  return false
end

local function save_config()
  store_write('config.txt', 'folder=' .. UI.folder .. '\n')
end
local function load_config()
  local raw = store_read('config.txt') or ''
  local folder = raw:match('folder=([^\n]+)')
  if folder and F.valid_folder(folder) then UI.folder = folder end
end

-- download history: book id -> filename saved
F.load_downloads = function()
  UI.downloaded = {}
  local raw = store_read('downloads.txt')
  if not raw then return end
  for line in raw:gmatch('[^\n]+') do
    local id, name = line:match('^(%d+)\t(.*)$')
    if id then UI.downloaded[tonumber(id)] = name end
  end
end
F.record_download = function(id, name)
  UI.downloaded[id] = name
  local lines = {}
  for k, v in pairs(UI.downloaded) do
    lines[#lines + 1] = k .. '\t' .. v
  end
  table.sort(lines)
  store_write('downloads.txt', table.concat(lines, '\n') .. '\n')
end
F.has_check = function(id) return id ~= nil and UI.downloaded[id] ~= nil end

------------------------------------------------------------------ filenames
local function safe_filename(name, max)
  max = max or 110
  local s = tostring(name or ''):gsub('[%z\1-\31\127\\/:*?"<>|]', '_')
  s = s:gsub('^[%. ]+', ''):gsub('[%. ]+$', '')
  if #s > max then
    local ext = s:match('(%.[^.]+)$') or ''
    if #ext > 10 then ext = '' end
    local cut = max - #ext
    while cut > 0 do
      local b = s:byte(cut + 1) or 0
      if b >= 0x80 and b < 0xC0 then cut = cut - 1 else break end
    end
    s = s:sub(1, cut):gsub('[%. ]+$', '') .. ext
  end
  if s == '' then s = 'book.epub' end
  return s
end
F.safe_filename = safe_filename

-- "Austen, Jane" -> "Jane Austen" for filenames; plain names pass
local function author_display(name)
  local last, first = tostring(name or ''):match('^([^,]+),%s*(.+)$')
  if last and first then return first .. ' ' .. last end
  return tostring(name or '')
end
F.author_display = author_display

local function book_filename(book)
  local base = book.title or 'book'
  if book.author1 and book.author1 ~= '' then
    base = base .. ' - ' .. author_display(book.author1)
  end
  return safe_filename(base .. '.epub')
end
F.book_filename = book_filename

------------------------------------------------------------------ Gutendex
-- List URL: English public-domain EPUBs only. Gutendex orders by
-- popularity by default; page is 1-based, 32 per page.
local function list_url(kind, q, page)
  -- no mime_type filter: it makes Gutendex queries slower /
  -- uncached, and pick_epub already handles format choice
  local parts = { 'languages=en', 'copyright=false' }
  if kind == 'search' and q and q ~= '' then
    parts[#parts + 1] = 'search=' .. url_encode(q)
  elseif kind == 'topic' and q and q ~= '' then
    parts[#parts + 1] = 'topic=' .. url_encode(q)
  end
  if page and page > 1 then parts[#parts + 1] = 'page=' .. page end
  return API .. '?' .. table.concat(parts, '&')
end
F.list_url = list_url

-- Pick the EPUB URL from a formats table: EPUB3 with images
-- first (gutenberg.org/ebooks/<id>.epub3.images), then EPUB3,
-- then any epub+zip. Returns nil when no EPUB is offered.
local function pick_epub(formats)
  if type(formats) ~= 'table' then return nil end
  local best, best_score = nil, -1
  for mime, url in pairs(formats) do
    if type(url) == 'string'
        and tostring(mime):lower():find('epub', 1, true) then
      local u = url:lower()
      local score = 0
      if u:find('epub3', 1, true) then score = score + 2 end
      if u:find('images', 1, true)
          and not u:find('noimages', 1, true) then
        score = score + 1
      end
      if score > best_score then best, best_score = url, score end
    end
  end
  return best
end
F.pick_epub = pick_epub

-- Strip one Gutendex book object to what the screens show.
local function book_row(b)
  if type(b) ~= 'table' or not b.id then return nil end
  local authors, author1 = {}, nil
  if type(b.authors) == 'table' then
    for _, a in ipairs(b.authors) do
      if type(a) == 'table' and a.name then
        if not author1 then author1 = a.name end
        local years = ''
        if a.birth_year or a.death_year then
          years = ' (' .. tostring(a.birth_year or '?')
            .. '-' .. tostring(a.death_year or '') .. ')'
        end
        authors[#authors + 1] = a.name .. years
      end
    end
  end
  local subjects = {}
  if type(b.subjects) == 'table' then
    for i, s in ipairs(b.subjects) do
      if i > 5 then break end
      subjects[#subjects + 1] = tostring(s)
    end
  end
  local summary = ''
  if type(b.summaries) == 'table' and type(b.summaries[1]) == 'string' then
    summary = short(b.summaries[1], 700)
  end
  local langs = {}
  if type(b.languages) == 'table' then
    for _, l in ipairs(b.languages) do langs[#langs + 1] = tostring(l) end
  end
  return {
    id = tonumber(b.id),
    title = tostring(b.title or 'Untitled'):gsub('%s+', ' '),
    authors = table.concat(authors, '; '),
    author1 = author1,
    subjects = table.concat(subjects, ' · '),
    summary = summary,
    lang = table.concat(langs, ', '),
    downloads = tonumber(b.download_count) or 0,
    epub = pick_epub(b.formats),
  }
end
F.book_row = book_row

------------------------------------------------------------------ network
local function body_snippet(body)
  if type(body) ~= 'string' then return '' end
  return short(body:gsub('<[^>]*>', ' '), 90)
end

F.reset_flags = function()
  pending, busy = nil, nil
  UI.loading, UI.dl_id, UI.progress = nil, nil, nil
  pcall(function() ctx.files:remove(C.TMP) end)
  pcall(function() ctx.files:remove(C.TMPCHUNK) end)
end

-- opts: {url, save(name)|nil, headers|nil, allow_416|nil};
-- on_done(resp) / on_done(nil, err).
-- A new request supersedes any in-flight one. Save-to-file uses
-- the docdownloader-style minimal shape first (full options with
-- method/headers/timeout were refused with invalid_argument on
-- device in the Wandering Inn app), then the full shape. No
-- plain-body fallback for saves: an EPUB body would be capped.
-- Ranged saves (large-EPUB parts) need a Range header, so their
-- ladder is: save+headers only (no method/timeout), then
-- save+headers+timeout (the docdownloader shape), then the full
-- shape. Header+save is hardware-unverified in this app; an
-- invalid_argument (or a timeout, in case the no-timeout shape
-- gets a short firmware default) advances to the next shape.
-- Gutendex uncached queries can take tens of seconds, so the
-- timeout is 60s with a tick feeding the watchdog (the pattern
-- that keeps long waits from tripping the firmware watchdog).
local function request(opts, label, on_done)
  if pending then
    local old = pending
    pending, busy = nil, nil
    if old.handle then pcall(function() old.handle:cancel() end) end
  end
  pcall(function() ctx.net:keep_wifi(5 * 60 * 1000) end)
  local url = tostring(opts.url or ''):gsub('\\/', '/')
    :gsub('^%s+', ''):gsub('%s+$', '')
  local variants
  if opts.save and opts.headers then
    local full = { ['User-Agent'] = UA }
    for k, v in pairs(opts.headers) do full[k] = v end
    variants = {
      { url = url, save = { to = 'files', name = opts.save },
        headers = opts.headers },
      { url = url, save = { to = 'files', name = opts.save },
        headers = opts.headers, timeout_ms = 60000 },
      { url = url, method = 'GET', headers = full,
        save = { to = 'files', name = opts.save },
        timeout_ms = 60000 },
    }
  elseif opts.save then
    variants = {
      { url = url, save = { to = 'files', name = opts.save },
        timeout_ms = 60000 },
      { url = url, method = 'GET',
        headers = { ['User-Agent'] = UA },
        save = { to = 'files', name = opts.save },
        timeout_ms = 60000 },
    }
  else
    variants = { { url = url, method = 'GET',
      headers = { ['User-Agent'] = UA,
        ['Accept'] = 'application/json' },
      timeout_ms = 60000 } }
  end
  local variant_i = 1
  if not opts.silent then busy = label end
  local job = { tries = 0 }
  pending = job
  refresh()
  local attempt
  local function fail(msg)
    if pending == job then
      pending = nil
      if not opts.silent then busy = nil end
    end
    local okd, e = pcall(on_done, nil, msg)
    if not okd then
      F.reset_flags()
      status = 'Error: ' .. short(e, 60)
    end
    refresh()
  end
  local function retry_or_fail(msg)
    job.tries = job.tries + 1
    if job.tries <= 24 and ctx.after then
      local ok = pcall(function()
        ctx:after(250, function()
          if pending == job then attempt() end
        end)
      end)
      if ok then return end
    end
    fail(msg)
  end
  attempt = function()
    local cur = variants[variant_i]
    local ok, handle, herr = pcall(function()
      return ctx.net:request(cur, function(c, resp)
        if pending ~= job then return end
        if type(resp) == 'table' and resp.error
            and tostring(resp.error):lower():find('busy', 1, true)
            and (type(resp.body) ~= 'string' or resp.body == '')
            and not opts.save then
          retry_or_fail('network was occupied; tap again')
          return
        end
        local rerr_l = type(resp) == 'table'
          and tostring(resp.error or resp.err or ''):lower() or ''
        if opts.save and variant_i < #variants
            and (rerr_l:find('invalid_argument', 1, true)
              or (opts.headers
                and (rerr_l:find('timeout', 1, true)
                  or rerr_l:find('timed out', 1, true)))) then
          variant_i = variant_i + 1
          attempt()
          return
        end
        pending = nil
        if not opts.silent then busy = nil end
        local okh, e = pcall(function()
          if type(resp) ~= 'table' then
            on_done(nil, 'no answer from network'); return
          end
          local code = tonumber(resp.status) or tonumber(resp.code)
          local body = type(resp.body) == 'string' and resp.body or ''
          if code and code >= 300 and code < 400 then
            -- caller follows the redirect (gutenberg.org EPUBs)
            on_done({ status = code, body = body,
              headers = resp.headers, bytes = tonumber(resp.bytes) })
            return
          end
          if resp.error and body == '' and not opts.save then
            on_done(nil, tostring(resp.error)); return
          end
          if code and code >= 400
              and not (opts.allow_416 and code == 416) then
            local detail = body_snippet(body)
            on_done(nil, 'HTTP ' .. code
              .. (detail ~= '' and (': ' .. detail) or ''))
            return
          end
          on_done({ status = code, body = body,
            headers = resp.headers, ok = resp.ok,
            saved = resp.saved,
            bytes = tonumber(resp.bytes),
            rerr = resp.error or resp.err })
        end)
        if not okh then
          F.reset_flags()
          status = 'Error: ' .. short(e, 60)
          F.gc()
        end
        refresh()
      end)
    end)
    if ok and handle then job.handle = handle; return end
    if not ok or (not handle and herr) then
      local why = tostring(ok and herr or handle)
      if why:lower():find('busy', 1, true) then
        retry_or_fail('network was occupied; tap again')
      elseif why:lower():find('invalid_argument', 1, true)
          and variant_i < #variants then
        variant_i = variant_i + 1
        attempt()
      else
        fail('could not ask: ' .. short(why, 60))
      end
    end
  end
  local waited = 0
  local function tick()
    if pending ~= job then return end
    waited = waited + 5
    if ctx.budget then pcall(function() ctx.budget:extend() end) end
    if ctx.watchdog then pcall(function() ctx.watchdog:feed() end) end
    if ctx.longtask then pcall(function() ctx.longtask:feed() end) end
    pcall(function() ctx.net:keep_wifi(5 * 60 * 1000) end)
    if waited >= 75 then
      if job.handle then pcall(function() job.handle:cancel() end) end
      fail('network timed out; check Wi-Fi and tap again')
      return
    end
    if busy and label then
      busy = label .. string.rep('.', (waited / 5) % 4)
    end
    refresh()
    if ctx.after then pcall(function() ctx:after(5000, tick) end) end
  end
  if ctx.after then pcall(function() ctx:after(5000, tick) end) end
  attempt()
end

F.cancel_pending = function()
  if not pending then return end
  local old = pending
  pending, busy = nil, nil
  if old.handle then pcall(function() old.handle:cancel() end) end
end

------------------------------------------------------------------ lists
local rows_per_page  -- forward-declared (layout below)

local function api_page_for(ui_page)
  local per = rows_per_page()
  return math.floor((ui_page - 1) * per / C.API_PER) + 1
end
F.api_page_for = api_page_for

-- Gutendex uncached queries can hang or return an empty/garbled
-- body when their server is struggling; the raw detail (often
-- empty) is not useful on device. One clear message, and the
-- popup body tap re-runs the same query (see tap()).
local function list_failed(retry_fn)
  status = "Gutendex didn't reply. Their server may be slow"
    .. ' - tap to retry.'
  UI.retry = retry_fn
  UI.retry_status = status
end

local function load_list(kind, label, q, ui_page)
  UI.retry, UI.retry_status = nil, nil
  local gen = F.bump_gen()
  local keep_count = (kind == L.kind and q == L.q) and L.count or nil
  L = { kind = kind, label = label, q = q, count = keep_count,
    api_page = 0, base = 1, items = {}, ui_page = ui_page or 1 }
  screen = 'list'
  UI.loading = 'list'
  local want_api = api_page_for(L.ui_page)
  request({ url = list_url(kind, q, want_api) },
    'Loading books', function(resp, err)
      if gen ~= UI.gen then return end
      UI.loading = nil
      if not resp then
        list_failed(function()
          load_list(kind, label, q, ui_page) end)
        return
      end
      local okd, data = pcall(function()
        return ctx.json:decode(resp.body) end)
      if not okd or type(data) ~= 'table'
          or type(data.results) ~= 'table' then
        list_failed(function()
          load_list(kind, label, q, ui_page) end)
        return
      end
      local items = {}
      for _, b in ipairs(data.results) do
        local row = book_row(b)
        if row then items[#items + 1] = row end
      end
      L.count = tonumber(data.count) or #items
      L.api_page = want_api
      L.base = (want_api - 1) * C.API_PER + 1
      L.items = items
      L.next_url = type(data.next) == 'string' and data.next or nil
      L.prev_url = type(data.previous) == 'string'
        and data.previous or nil
      if L.count == 0 then
        status = 'No books found.'
      end
      F.gc()
    end)
  refresh()
end

-- Held items span one or more adjacent 32-book API chunks
-- (L.base = global index of items[1]) so a UI page crossing a
-- chunk boundary still shows a full page. Paging past the held
-- range fetches the neighboring chunk and merges it; jumping
-- far replaces the held range. Capped at ~4 chunks.
local function fetch_chunk(ui_page)
  local per = rows_per_page()
  local first = (ui_page - 1) * per + 1
  local last = math.min(ui_page * per, L.count or ui_page * per)
  local held_last = L.base + #L.items - 1
  if first >= L.base and (last <= held_last
      or held_last >= (L.count or 0)) then
    L.ui_page = ui_page
    return
  end
  local want_api
  if last > held_last and first <= held_last + 1 then
    want_api = math.floor(held_last / C.API_PER) + 1
  elseif first < L.base and last >= L.base - 1 then
    want_api = math.floor((L.base - 2) / C.API_PER) + 1
  else
    want_api = api_page_for(ui_page)
  end
  local gen = UI.gen
  local prev_ui = L.ui_page
  UI.retry, UI.retry_status = nil, nil
  UI.loading = 'list'
  request({ url = list_url(L.kind, L.q, want_api) },
    'Loading books', function(resp, err)
      if gen ~= UI.gen then return end
      UI.loading = nil
      if not resp then
        L.ui_page = prev_ui
        list_failed(function() fetch_chunk(ui_page) end)
        return
      end
      local okd, data = pcall(function()
        return ctx.json:decode(resp.body) end)
      if not okd or type(data) ~= 'table'
          or type(data.results) ~= 'table' then
        L.ui_page = prev_ui
        list_failed(function() fetch_chunk(ui_page) end)
        return
      end
      local items = {}
      for _, b in ipairs(data.results) do
        local row = book_row(b)
        if row then items[#items + 1] = row end
      end
      L.count = tonumber(data.count) or L.count
      local chunk_base = (want_api - 1) * C.API_PER + 1
      if chunk_base == L.base + #L.items then
        for _, r in ipairs(items) do L.items[#L.items + 1] = r end
        while #L.items > C.API_PER * 4 do
          table.remove(L.items, 1)
          L.base = L.base + 1
        end
      elseif chunk_base + #items == L.base then
        local merged = {}
        for _, r in ipairs(items) do merged[#merged + 1] = r end
        for _, r in ipairs(L.items) do merged[#merged + 1] = r end
        L.items = merged
        L.base = chunk_base
        while #L.items > C.API_PER * 4 do
          table.remove(L.items)
        end
      else
        L.items = items
        L.base = chunk_base
      end
      L.api_page = want_api
      L.ui_page = ui_page
      L.next_url = type(data.next) == 'string' and data.next or nil
      L.prev_url = type(data.previous) == 'string'
        and data.previous or nil
      F.gc()
    end)
  refresh()
end

local function ask_search()
  if UI.dl_id then
    status = 'Download in progress - wait for it to finish.'
    return
  end
  ctx.input:text({ title = 'Search title or author',
      text = (L.kind == 'search' and L.q) or '', max_bytes = 128 },
    function(c, q)
      if type(q) ~= 'string' then refresh(); return end
      q = q:gsub('^%s+', ''):gsub('%s+$', '')
      if q == '' then refresh(); return end
      load_list('search', 'Search', q, 1)
    end)
end

------------------------------------------------------------------ download
local function open_folder()
  local okf, folder = pcall(function()
    return ctx.files:folder(UI.folder) end)
  if okf and folder then return folder end
  return nil
end
local function folder_exists(folder, name)
  local ok, v = pcall(function() return folder:exists(name) end)
  return ok and v == true
end

local start_download  -- forward-declared for the retry popup

-- Human failure popup; tapping it re-runs the download (same
-- retry wiring as the Gutendex list popup). folder/target, when
-- given, is a partial file to remove so no truncated EPUB is
-- left on the shelf.
local function dl_fail(msg, book, folder, target)
  UI.dl_id, UI.progress, busy = nil, nil, nil
  pcall(function() ctx.files:remove(C.TMP) end)
  pcall(function() ctx.files:remove(C.TMPCHUNK) end)
  if folder and target then
    pcall(function() folder:remove(target) end)
  end
  status = msg
  if book then
    UI.retry = function() start_download(book) end
    UI.retry_status = msg
  else
    UI.retry, UI.retry_status = nil, nil
  end
  refresh()
end

local function finish_download(book, target)
  pcall(function() ctx.files:remove(C.TMP) end)
  pcall(function() ctx.files:remove(C.TMPCHUNK) end)
  UI.dl_id, UI.progress, busy = nil, nil, nil
  F.record_download(book.id, target)
  done_msg = {
    book.title,
    'Saved to ' .. UI.folder .. ' as ' .. target .. '.',
    'Exit the app to open it from your Bookshelf.',
  }
  screen = 'done'
  F.gc()
  refresh()
end

-- Firmware save-to-file size ceiling: a 13.6MB EPUB failed
-- on-device with rerr "http 200 13613858b, limit_exceeded".
local function is_limit_err(s, bytes)
  local l = tostring(s or ''):lower()
  if l:find('limit', 1, true) then return true end
  return s ~= nil and bytes ~= nil and bytes > 8 * 1024 * 1024
end
local function total_from_err(s)
  return tonumber(tostring(s or ''):match('(%d+)%s*bytes')
    or tostring(s or ''):match('(%d+)b[^%a]')
    or tostring(s or ''):match('(%d+)b$'))
end
local function header_of(resp, name)
  if type(resp) ~= 'table' or type(resp.headers) ~= 'table' then
    return nil
  end
  for k, v in pairs(resp.headers) do
    if tostring(k):lower() == name then return v end
  end
  return nil
end

-- Copy the downloaded temp EPUB into the chosen folder in
-- slices (watchdog), verifying it really is a zip/EPUB first.
local function copy_to_folder(book, folder, target)
  local off, total, first = 0, 0, true
  local function step()
    if ctx.budget then pcall(function() ctx.budget:extend() end) end
    if ctx.watchdog then pcall(function() ctx.watchdog:feed() end) end
    if ctx.longtask then pcall(function() ctx.longtask:feed() end) end
    local ok, data = pcall(function()
      return ctx.files:read(C.TMP, off, C.CHUNK) end)
    if not ok or type(data) ~= 'string' then
      if total > 0 and not first then
        -- read past end on some firmware: treat as finished
        data = ''
      else
        dl_fail('Download failed - tap to retry.',
          book, folder, target)
        return
      end
    end
    if first then
      if data:sub(1, 2) ~= 'PK' then
        dl_fail('Download failed: that was not an EPUB file.',
          book, folder, target)
        return
      end
    end
    if #data > 0 then
      local wok, wres, werr
      if first then
        wok, wres, werr = pcall(function()
          return folder:write(target, data) end)
      else
        wok, wres, werr = pcall(function()
          return folder:append(target, data) end)
      end
      if not wok or wres == false
          or (wres == nil and werr ~= nil) then
        dl_fail('Download failed: could not save to '
          .. UI.folder .. ' - tap to retry.',
          book, folder, target)
        return
      end
      total = total + #data
      off = off + #data
      first = false
      busy = 'Saving ' .. short(book.title, 40)
      refresh()
    end
    if #data < C.CHUNK then
      finish_download(book, target)
      return
    end
    if ctx.after then
      local ok2 = pcall(function() ctx:after(1, step) end)
      if ok2 then return end
    end
    step()
  end
  step()
end

-- Fallback for EPUBs over the firmware's single-save ceiling:
-- fetch in Range parts (C.RANGE_CHUNK each), appending each part
-- to the target in slices. url is the final (post-redirect)
-- URL; total may be nil, in which case Content-Range, a short
-- part, or a 416 ends the download. A 200 answer means the
-- server ignored Range -- abort rather than save a truncated
-- or oversized whole-file attempt.
local function chunked_download(book, folder, target, url, total)
  local off, first, hops = 0, true, 0
  local function part_fail()
    dl_fail('Download failed partway - tap to retry.',
      book, folder, target)
  end
  local function too_large()
    local size = total and string.format(' (%d MB)',
      math.floor(total / 1048576 + 0.5)) or ''
    dl_fail('Download failed: file too large' .. size
      .. ' - tap to retry.', book, folder, target)
  end
  -- Append the first n bytes of the part temp file to target.
  local function append_part(n, done)
    local pos = 0
    local function step()
      if ctx.budget then pcall(function() ctx.budget:extend() end) end
      if ctx.watchdog then pcall(function() ctx.watchdog:feed() end) end
      if ctx.longtask then pcall(function() ctx.longtask:feed() end) end
      local want = math.min(C.CHUNK, n - pos)
      local ok, data = pcall(function()
        return ctx.files:read(C.TMPCHUNK, pos, want) end)
      if not ok or type(data) ~= 'string' or #data == 0 then
        part_fail()
        return
      end
      if first and pos == 0 and data:sub(1, 2) ~= 'PK' then
        dl_fail('Download failed: that was not an EPUB file.',
          book, folder, target)
        return
      end
      local wok, wres, werr
      if first and pos == 0 then
        wok, wres, werr = pcall(function()
          return folder:write(target, data) end)
      else
        wok, wres, werr = pcall(function()
          return folder:append(target, data) end)
      end
      if not wok or wres == false
          or (wres == nil and werr ~= nil) then
        dl_fail('Download failed: could not save to '
          .. UI.folder .. ' - tap to retry.',
          book, folder, target)
        return
      end
      pos = pos + #data
      if pos < n then
        if ctx.after then
          local ok2 = pcall(function() ctx:after(1, step) end)
          if ok2 then return end
        end
        step()
        return
      end
      pcall(function() ctx.files:remove(C.TMPCHUNK) end)
      done()
    end
    step()
  end
  local fetch_part
  fetch_part = function()
    if total and off >= total then
      finish_download(book, target)
      return
    end
    local last = off + C.RANGE_CHUNK - 1
    if total and last >= total then last = total - 1 end
    local want = last - off + 1
    UI.progress = total and (off / total) or nil
    local label = 'Downloading ' .. short(book.title, 32)
    if total then
      label = label .. string.format(' %d/%d MB',
        math.floor(off / 1048576),
        math.ceil(total / 1048576))
    end
    pcall(function() ctx.files:remove(C.TMPCHUNK) end)
    request({ url = url, save = C.TMPCHUNK, allow_416 = true,
        headers = { Range = 'bytes=' .. off .. '-' .. last } },
      label,
      function(resp, err)
        if not resp then
          if is_limit_err(err) then too_large() else part_fail() end
          return
        end
        if resp.status and resp.status >= 300
            and resp.status < 400 then
          local loc = header_of(resp, 'location')
          if loc and loc ~= '' and hops < 5 then
            hops = hops + 1
            if loc:sub(1, 1) == '/' then
              loc = 'https://www.gutenberg.org' .. loc
            end
            url = loc
            fetch_part()
            return
          end
          part_fail()
          return
        end
        if resp.status == 416 then
          -- past the end: done if we already have bytes and
          -- either the total is unknown or fully covered
          if off > 0 and (not total or off >= total) then
            finish_download(book, target)
          else
            part_fail()
          end
          return
        end
        if resp.rerr then
          if is_limit_err(resp.rerr, resp.bytes) then
            too_large()
          else
            part_fail()
          end
          return
        end
        if resp.status == 200 and (not total or want < total) then
          dl_fail('Download failed: the server would not send'
            .. ' this large file in parts - tap to retry.',
            book, folder, target)
          return
        end
        local cr = header_of(resp, 'content-range')
        if type(cr) == 'string' then
          local a, _, t = cr:match('bytes%s+(%d+)-(%d+)/(%d+)')
          if a and tonumber(a) ~= off then part_fail(); return end
          if t then total = tonumber(t) end
        end
        local ok, got = pcall(function()
          return ctx.files:size(C.TMPCHUNK) end)
        got = (ok and tonumber(got)) or resp.bytes or 0
        if got <= 0 then part_fail(); return end
        local take = math.min(got, want)
        append_part(take, function()
          off = off + take
          first = false
          UI.progress = total and (off / total) or nil
          if total and off >= total then
            finish_download(book, target)
          elseif not total and got < want then
            finish_download(book, target)  -- short part = EOF
          else
            fetch_part()
          end
        end)
      end)
  end
  fetch_part()
end

start_download = function(book)
  if UI.dl_id then
    status = 'Download in progress - wait for it to finish.'
    return
  end
  if not book or not book.epub then
    status = 'No EPUB available for this book.'
    return
  end
  local folder = open_folder()
  if not folder then
    status = 'Could not open the ' .. UI.folder .. ' folder.'
    return
  end
  local target = book_filename(book)
  if folder_exists(folder, target) then
    local stem = target:gsub('%.epub$', '')
    for i = 2, 99 do
      local cand = stem .. ' (' .. i .. ').epub'
      if not folder_exists(folder, cand) then target = cand; break end
    end
  end
  UI.dl_id = book.id
  UI.progress = nil
  UI.retry, UI.retry_status = nil, nil
  status = nil
  pcall(function() ctx.files:remove(C.TMP) end)
  pcall(function() ctx.files:remove(C.TMPCHUNK) end)
  local hops = 0
  local function fetch(url)
    request({ url = url, save = C.TMP },
      'Downloading ' .. short(book.title, 40),
      function(resp, err)
        if not resp then
          if is_limit_err(err) then
            chunked_download(book, folder, target, url,
              total_from_err(err))
          else
            dl_fail('Download failed - tap to retry.', book)
          end
          return
        end
        if resp.status and resp.status >= 300
            and resp.status < 400 then
          local loc = header_of(resp, 'location')
          if loc and loc ~= '' and hops < 5 then
            hops = hops + 1
            if loc:sub(1, 1) == '/' then
              loc = 'https://www.gutenberg.org' .. loc
            end
            fetch(loc)
            return
          end
          dl_fail('Download failed - tap to retry.', book)
          return
        end
        if resp.rerr then
          -- e.g. "http 200 13613858b, limit_exceeded" on a
          -- large EPUB: retry the same final URL in parts
          if is_limit_err(resp.rerr, resp.bytes) then
            chunked_download(book, folder, target, url,
              total_from_err(resp.rerr))
          else
            dl_fail('Download failed - tap to retry.', book)
          end
          return
        end
        busy = 'Saving ' .. short(book.title, 40)
        refresh()
        copy_to_folder(book, folder, target)
      end)
  end
  fetch(book.epub)
end

------------------------------------------------------------------ layout/draw
F.is_sub = function() return screen == 'detail' or screen == 'done' end
F.page_strip_y = function() return F.is_sub() and BTN_Y or PAGE_Y end
local function list_bottom() return F.page_strip_y() - C.CONTENT_GAP end

local function current_header()
  if screen == 'list' then
    if L.kind == 'popular' then
      return 'Popular', 'Project Gutenberg'
    elseif L.kind == 'search' then
      local sub = '"' .. tostring(L.q or '') .. '"'
      if L.count then sub = sub .. ' · ' .. commas(L.count) .. ' books' end
      return 'Search', sub
    else
      local sub = 'Project Gutenberg'
      if L.count then sub = commas(L.count) .. ' books' end
      return L.label, sub
    end
  elseif screen == 'topics' then
    return 'Topics', 'Project Gutenberg'
  elseif screen == 'detail' and detail then
    return detail.title, detail.authors
  elseif screen == 'done' then
    return 'EPUB saved', ''
  elseif screen == 'settings' then
    return 'Settings', ''
  end
  return '', ''
end

local function header_layout(title, sub)
  local left = F.is_sub() and C.HEAD_BACK_DX or 0
  local reserve = (screen == 'detail') and C.HEAD_ICON_DX or 0
  local width = W - 2 * SIDE - left - reserve
  local tlines = {}
  wrap_into(tlines, tostring(title or ''), 'large', width)
  if #tlines == 0 then tlines = { '' } end
  if #tlines > 2 then
    tlines[2] = fit(tlines[2] .. ' '
      .. table.concat(tlines, ' ', 3), 'large', width)
    for i = #tlines, 3, -1 do tlines[i] = nil end
  end
  local sub_lines = {}
  if sub and sub ~= '' then
    wrap_into(sub_lines, sub, 'small', width)
    while #sub_lines > 2 do table.remove(sub_lines) end
  end
  local sub_h = #sub_lines > 0
    and (6 + #sub_lines * line_height('small')
      + (#sub_lines - 1) * 2 + 6) or 12
  return { title_lines = tlines, sub_lines = sub_lines, left = left,
    bottom = 24 + #tlines * line_height('large') + sub_h }
end

header_bottom = function()
  local title, sub = current_header()
  return header_layout(title, sub).bottom
end

local function list_top() return header_bottom() end
rows_per_page = function()
  return math.max(1, math.floor((list_bottom() - list_top()) / C.ROW_H))
end
local function page_count(n)
  return math.max(1, math.ceil(n / rows_per_page()))
end

local function draw_header(gg, title, sub)
  local L2 = header_layout(title, sub)
  local y = 24
  for _, l in ipairs(L2.title_lines) do
    gg:text(SIDE + L2.left, y, l, { font = font('large') })
    y = y + line_height('large')
  end
  if #L2.sub_lines > 0 then
    y = y + 6
    for _, l in ipairs(L2.sub_lines) do
      gg:text(SIDE + L2.left, y, l, { font = font('small') })
      y = y + line_height('small') + 2
    end
  end
  gg:line(SIDE, L2.bottom, W - SIDE, L2.bottom,
    { line_width = C.HEAD_LW })
end

local function draw_icon(gg, name, cx, cy)
  local lw = { line_width = C.ICON_LW }
  if name == 'books' then
    gg:rect(cx - 14, cy - 13, 7, 26, lw)
    gg:rect(cx - 5, cy - 16, 7, 29, lw)
    gg:line(cx + 6, cy + 13, cx + 13, cy - 12, lw)
    gg:line(cx + 13, cy - 12, cx + 17, cy - 10, lw)
    gg:line(cx + 17, cy - 10, cx + 10, cy + 15, lw)
    gg:line(cx - 16, cy + 16, cx + 17, cy + 16, lw)
  elseif name == 'topics' then  -- 4-square grid
    for _, dx in ipairs({ -15, 3 }) do
      for _, dy in ipairs({ -15, 3 }) do
        gg:rect(cx + dx, cy + dy, 12, 12, lw)
      end
    end
  elseif name == 'search' then  -- magnifier
    gg:circle(cx - 4, cy - 4, 11, lw)
    gg:line(cx + 4, cy + 4, cx + 15, cy + 15, lw)
  elseif name == 'settings' then
    local pts, teeth = {}, 8
    for i = 0, teeth * 4 - 1 do
      local phase = i % 4
      local r = (phase == 1 or phase == 2) and 16 or 11.5
      local a = i * math.pi / (teeth * 2) - math.pi / 2
      pts[#pts + 1] = math.floor(cx + r * math.cos(a) + 0.5)
      pts[#pts + 1] = math.floor(cy + r * math.sin(a) + 0.5)
    end
    gg:polygon(pts, lw)
    gg:circle(cx, cy, 5, lw)
  elseif name == 'back' then
    gg:line(cx + 14, cy, cx - 14, cy, lw)
    gg:line(cx - 14, cy, cx - 5, cy - 9, lw)
    gg:line(cx - 14, cy, cx - 5, cy + 9, lw)
  elseif name == 'download' then
    gg:line(cx, cy - 16, cx, cy + 7, lw)
    gg:line(cx, cy + 7, cx - 9, cy - 2, lw)
    gg:line(cx, cy + 7, cx + 9, cy - 2, lw)
    gg:line(cx - 16, cy + 3, cx - 16, cy + 16, lw)
    gg:line(cx - 16, cy + 16, cx + 16, cy + 16, lw)
    gg:line(cx + 16, cy + 16, cx + 16, cy + 3, lw)
  elseif name == 'check' then
    gg:line(cx - 11, cy + 1, cx - 3, cy + 9, lw)
    gg:line(cx - 3, cy + 9, cx + 12, cy - 9, lw)
  end
end

local function header_icon_cy()
  local title, sub = current_header()
  local L2 = header_layout(title, sub)
  local content_bottom = L2.bottom - (#L2.sub_lines > 0 and 6 or 12)
  return math.floor((24 + content_bottom) / 2)
end

local function draw_progress_ring(gg, cx, cy, r)
  r = r or 18
  gg:circle(cx, cy, r, { line_width = 2 })
  local frac = UI.progress or ((now_sec() % 2) / 2)
  frac = math.max(0, math.min(1, frac))
  local steps = math.max(1, math.floor(frac * 24))
  local prevx, prevy
  for i = 0, steps do
    local a = -math.pi / 2 + (i / 24) * math.pi * 2
    local px = math.floor(cx + r * math.cos(a) + 0.5)
    local py = math.floor(cy + r * math.sin(a) + 0.5)
    if prevx then gg:line(prevx, prevy, px, py, { line_width = 5 }) end
    prevx, prevy = px, py
  end
end

-- visible slice of the held API chunk for the current UI page
local function visible_items()
  local per = rows_per_page()
  local global_first = (L.ui_page - 1) * per + 1
  local start = global_first - L.base + 1
  local out = {}
  for i = start, math.min(start + per - 1, #L.items) do
    if L.items[i] then out[#out + 1] = L.items[i] end
  end
  return out
end

local function download_ring_visible()
  if not UI.dl_id then return false end
  if screen == 'detail' then
    return detail ~= nil and detail.id == UI.dl_id
  end
  if screen == 'list' then
    for _, b in ipairs(visible_items()) do
      if b.id == UI.dl_id then return true end
    end
  end
  return false
end

local function draw_rows(gg)
  local top = list_top()
  if UI.loading == 'list' and #L.items == 0 then
    local y = top + 18
    for _ = 1, 6 do
      gg:rect(SIDE, y, math.floor((W - 2 * SIDE) * 0.8), 14,
        { line_width = 1, color = C.SKELETON_COLOR })
      gg:rect(SIDE, y + 28, math.floor((W - 2 * SIDE) * 0.45), 10,
        { line_width = 1, color = C.SKELETON_COLOR })
      y = y + C.ROW_H
    end
    return
  end
  local y = top
  if screen == 'topics' then
    local per = rows_per_page()
    local first = (topics_page - 1) * per + 1
    for i = first, math.min(first + per - 1, #TOPICS) do
      gg:text(SIDE, y + 12, TOPICS[i][1], { font = font('medium') })
      y = y + C.ROW_H
      gg:line(SIDE, y, W - SIDE, y, { line_width = C.RULE_LW })
    end
    return
  end
  for _, b in ipairs(visible_items()) do
    local reserve = 76
    gg:text(SIDE, y + 12,
      fit(b.title, 'medium', W - 2 * SIDE - reserve),
      { font = font('medium') })
    local sub = author_display(b.author1 or '')
    if b.downloads > 0 then
      sub = (sub ~= '' and (sub .. ' · ') or '')
        .. commas(b.downloads) .. ' downloads'
    end
    if sub ~= '' then
      gg:text(SIDE, y + 12 + line_height('medium') + 4,
        fit(sub, 'small', W - 2 * SIDE - reserve),
        { font = font('small') })
    end
    local cx = W - SIDE - 28
    local cy = y + math.floor(C.ROW_H / 2)
    if UI.dl_id and b.id == UI.dl_id then
      draw_progress_ring(gg, cx, cy)
    elseif F.has_check(b.id) then
      -- checkmark replaces the download icon; tapping it
      -- downloads again
      draw_icon(gg, 'check', cx, cy)
    elseif b.epub then
      draw_icon(gg, 'download', cx, cy)
    end
    y = y + C.ROW_H
    gg:line(SIDE, y, W - SIDE, y, { line_width = C.RULE_LW })
  end
end

local function detail_layout()
  local lines = {}
  if not detail then return { lines = lines, lh = 30, y = 0 } end
  local function para(text, gap)
    if text and text ~= '' then
      wrap_into(lines, text, 'medium', W - 2 * SIDE)
      if gap then lines[#lines + 1] = '' end
    end
  end
  local meta = {}
  if detail.downloads > 0 then
    meta[#meta + 1] = commas(detail.downloads) .. ' downloads'
  end
  if detail.lang ~= '' then meta[#meta + 1] = detail.lang end
  meta[#meta + 1] = 'Gutenberg #' .. tostring(detail.id)
  para(table.concat(meta, ' · '), true)
  para(detail.subjects, true)
  para(detail.summary, false)
  local lh = line_height('medium') + 6
  local y = header_bottom() + 24
  local btn = { x = math.floor(W / 2 - 140), y = BTN_Y - 92,
    w = 280, h = 68 }
  -- keep text clear of the button
  local max_lines = math.max(1,
    math.floor((btn.y - 16 - y) / lh))
  while #lines > max_lines do table.remove(lines) end
  return { lines = lines, lh = lh, y = y, btn = btn }
end

local function draw_detail(gg)
  local D = detail_layout()
  local y = D.y
  for _, l in ipairs(D.lines) do
    if l ~= '' then
      gg:text(SIDE, y, l, { font = font('medium') })
    end
    y = y + D.lh
  end
  local b = D.btn
  gg:rect(b.x, b.y, b.w, b.h, { line_width = C.RULE_LW })
  local label = F.has_check(detail.id)
    and 'Download again' or 'Download EPUB'
  if not detail.epub then label = 'No EPUB available' end
  local tw = measure('medium', label)
  gg:text(math.floor(W / 2 - tw / 2),
    b.y + math.floor((b.h - line_height('medium')) / 2),
    label, { font = font('medium') })
end

local function page_info()
  if screen == 'list' then
    return L.ui_page, page_count(L.count or #L.items)
  elseif screen == 'topics' then
    return topics_page, page_count(#TOPICS)
  end
  return nil
end

local function page_layout()
  local page, count = page_info()
  if not page or not count then return nil end
  if count <= 1 and not F.is_sub() then return nil end
  local label = page .. '/' .. count
  local label_w = measure('medium', label)
  local label_x = math.floor(W / 2 - label_w / 2)
  local cy = F.is_sub() and (BTN_Y + math.floor(BTN_H / 2))
    or (PAGE_Y + math.floor(C.PAGE_H / 2))
  local half = 5
  local dbl_half = half + C.PAGE_DOUBLE_DX / 2
  local prev_cx = label_x - C.PAGE_GAP - half
  local next_cx = label_x + label_w + C.PAGE_GAP + half
  local jump_prev_cx = prev_cx - half - C.PAGE_GAP - dbl_half
  local jump_next_cx = next_cx + half + C.PAGE_GAP + dbl_half
  local d = C.PAGE_DOUBLE_DX / 2
  return { page = page, count = count, label = label,
    label_x = label_x, label_w = label_w, cy = cy,
    label_y = cy - math.floor(line_height('medium') / 2),
    prev_cx = prev_cx, next_cx = next_cx,
    jump_prev_inner_cx = jump_prev_cx + d,
    jump_prev_outer_cx = jump_prev_cx - d,
    jump_next_inner_cx = jump_next_cx - d,
    jump_next_outer_cx = jump_next_cx + d,
    jump_prev_edge = prev_cx - half - C.PAGE_GAP / 2,
    jump_next_edge = next_cx + half + C.PAGE_GAP / 2 }
end

local function draw_page_indicator(gg)
  local L2 = page_layout()
  if not L2 then return end
  local kind = UI.flash and UI.flash.screen == screen
    and UI.flash.kind or nil
  gg:text(L2.label_x, L2.label_y, L2.label, { font = font('medium') })
  local function chev(cx, dir, pressed)
    local lw = { line_width = pressed and C.ICON_LW or C.PAGE_LW }
    gg:line(cx - dir * 5, L2.cy - 9, cx + dir * 5, L2.cy, lw)
    gg:line(cx + dir * 5, L2.cy, cx - dir * 5, L2.cy + 9, lw)
  end
  chev(L2.prev_cx, -1, kind == 'prev')
  chev(L2.jump_prev_inner_cx, -1, kind == 'jump_prev')
  chev(L2.jump_prev_outer_cx, -1, kind == 'jump_prev')
  chev(L2.next_cx, 1, kind == 'next')
  chev(L2.jump_next_inner_cx, 1, kind == 'jump_next')
  chev(L2.jump_next_outer_cx, 1, kind == 'jump_next')
end

------------------------------------------------------------------ popups
F.status_is_error = function(text)
  local t = tostring(text or ''):lower()
  for _, pat in ipairs({ 'failed', 'error', 'could not',
      "didn't reply", 'no epub', 'timed out' }) do
    if t:find(pat, 1, true) then return true end
  end
  return false
end

local function popup_layout()
  if busy and busy ~= '' and download_ring_visible() then
    return nil  -- progress circle is at the row/title icon
  end
  local text = (busy and busy ~= '') and busy or status
  if not text or text == '' then return nil end
  local is_busy = type(busy) == 'string' and busy ~= ''
  local pad, close_w = C.POPUP_PAD, is_busy and 64 or 52
  local w = W - 2 * SIDE
  local lines = {}
  wrap_into(lines, text, 'small', w - pad * 2 - close_w)
  while #lines > 6 do table.remove(lines) end
  local lh = line_height('small') + 2
  local h = pad * 2 + #lines * lh - 2
  return { x = SIDE, y = math.floor((H - h) / 2), w = w, h = h,
    pad = pad, lines = lines, lh = lh, busy = is_busy or nil,
    text = text,
    close = not is_busy and { x = SIDE + w - close_w,
      y = math.floor((H - h) / 2), w = close_w, h = 56 } or nil }
end

local function draw_popup(gg)
  local P = popup_layout()
  if not P then return end
  gg:rect(P.x, P.y, P.w, P.h, { fill = true, color = 0 })
  gg:rect(P.x, P.y, P.w, P.h, { line_width = C.HEAD_LW })
  local y = P.y + P.pad
  for _, l in ipairs(P.lines) do
    gg:text(P.x + P.pad, y, l, { font = font('small') })
    y = y + P.lh
  end
  if P.busy then
    draw_progress_ring(gg, P.x + P.w - 44,
      P.y + math.floor(P.h / 2))
  end
  if P.close then
    local cx = P.close.x + math.floor(P.close.w / 2)
    local cy = P.y + P.pad + math.floor(line_height('small') / 2)
    local lw = { line_width = C.ICON_LW }
    gg:line(cx - 9, cy - 9, cx + 9, cy + 9, lw)
    gg:line(cx + 9, cy - 9, cx - 9, cy + 9, lw)
  end
end

local function status_watch()
  if busy and busy ~= '' then UI.status_seen = nil; return end
  if not status or status == '' then UI.status_seen = nil; return end
  if UI.status_seen ~= status then
    UI.status_seen = status
    UI.status_at = now_sec()
    return
  end
  local limit = F.status_is_error(status)
    and C.STATUS_MS or C.NOTICE_MS
  if now_sec() - (UI.status_at or 0) >= limit / 1000 then
    status, UI.status_seen = nil, nil
    UI.retry, UI.retry_status = nil, nil
  end
end

------------------------------------------------------------------ settings/done
local function settings_layout()
  local y = header_bottom() + 20
  local rows = {}
  rows[#rows + 1] = { kind = 'label', y = y, h = 34,
    text = 'Save EPUBs to:' }
  y = y + 34
  for _, name in ipairs(C.FOLDERS) do
    rows[#rows + 1] = { kind = 'folder', y = y, h = 42, name = name }
    y = y + 44
  end
  return rows, y
end

local function draw_settings(gg)
  local rows, bottom = settings_layout()
  for _, r in ipairs(rows) do
    if r.kind == 'label' then
      gg:text(SIDE, r.y, r.text, { font = font('medium') })
    elseif r.kind == 'folder' then
      local cy = r.y + math.floor(r.h / 2)
      gg:circle(SIDE + 16, cy, 13, { line_width = C.RULE_LW })
      if UI.folder == r.name then
        gg:circle(SIDE + 16, cy, 6, { fill = true })
      end
      gg:text(SIDE + 48,
        r.y + math.floor((r.h - line_height('medium')) / 2),
        r.name, { font = font('medium') })
    end
  end
  local lines = {
    'Version ' .. C.VERSION,
    'Developed by jpazer',
    'Built in conjunction with Muse (Meta AI)',
  }
  local y = math.max(bottom + 24, PAGE_Y - #lines * 26 - 8)
  for _, l in ipairs(lines) do
    gg:text(SIDE, y, fit(l, 'small', W - 2 * SIDE),
      { font = font('small') })
    y = y + 26
  end
end

local function done_layout()
  local lines = {}
  for _, para in ipairs(done_msg or {}) do
    wrap_into(lines, para, 'medium', W - 2 * SIDE)
    lines[#lines + 1] = ''
  end
  local lh = line_height('medium') + 8
  local y = header_bottom() + 36
  return { lines = lines, lh = lh, y = y,
    exit = { x = math.floor(W / 2 - 110),
      y = y + #lines * lh + 24, w = 220, h = 68 } }
end

local function draw_done(gg)
  local D = done_layout()
  local y = D.y
  for _, l in ipairs(D.lines) do
    if l ~= '' then gg:text(SIDE, y, l, { font = font('medium') }) end
    y = y + D.lh
  end
  local e = D.exit
  gg:rect(e.x, e.y, e.w, e.h, { line_width = C.RULE_LW })
  local label = 'Exit app'
  local tw = measure('medium', label)
  gg:text(math.floor(W / 2 - tw / 2),
    e.y + math.floor((e.h - line_height('medium')) / 2),
    label, { font = font('medium') })
end

------------------------------------------------------------------ nav bar
local function build_buttons()
  buttons = {}
  if F.is_sub() then return end
  local function add(label, fn, icon, active)
    buttons[#buttons + 1] = { label, fn, icon, active }
  end
  local function go_tab(name)
    if UI.dl_id then
      status = 'Download in progress - wait for it to finish.'
      return
    end
    if name == 'popular' then
      if screen == 'list' and L.kind == 'popular'
          and #L.items > 0 then
        load_list('popular', 'Popular', nil, 1)  -- re-tap refreshes
      else
        load_list('popular', 'Popular', nil, 1)
      end
    elseif name == 'topics' then
      F.bump_gen()
      F.cancel_pending()
      UI.loading = nil
      screen = 'topics'
    elseif name == 'search' then
      ask_search()
    else
      F.bump_gen()
      F.cancel_pending()
      UI.loading = nil
      screen = 'settings'
    end
  end
  add('Popular', function() go_tab('popular') end, 'books',
    screen == 'list' and L.kind == 'popular')
  add('Topics', function() go_tab('topics') end, 'topics',
    screen == 'topics'
      or (screen == 'list' and L.kind == 'topic'))
  add('Search', function() go_tab('search') end, 'search',
    screen == 'list' and L.kind == 'search')
  add('Settings', function() go_tab('settings') end, 'settings',
    screen == 'settings')
end

local function draw_buttons(gg)
  local n = #buttons
  if n == 0 then return end
  local cy = BTN_Y + math.floor(BTN_H / 2) - 4
  for i, b in ipairs(buttons) do
    local slot = W / n
    local x = math.floor(slot * (i - 1))
    local bw = math.floor(slot * i) - x
    b.x, b.w = x, bw
    local cx = x + math.floor(bw / 2)
    draw_icon(gg, b[3], cx, cy)
    if b[4] then gg:circle(cx, cy + 26, 4, { fill = true }) end
  end
end

local function sync_screen()
  local okw, w = pcall(function() return tonumber(ctx.screen.width) end)
  local okh, h = pcall(function() return tonumber(ctx.screen.height) end)
  w, h = (okw and w and w > 0) and w or 480,
    (okh and h and h > 0) and h or 800
  if w == W and h == H then return end
  W, H = w, h
  BTN_Y = H - BTN_H - 8
  PAGE_Y = BTN_Y - C.PAGE_H
  F.clear_measure_cache()
end

function on_draw(c, gg)
  if not gg then return end
  sync_screen()
  local ok, e = pcall(function()
    gg:clear(0)
    local htitle, hsub = current_header()
    if htitle ~= '' then draw_header(gg, htitle, hsub) end
    if F.is_sub() then
      draw_icon(gg, 'back', SIDE + 18, header_icon_cy())
    end
    if screen == 'detail' and detail then
      local cy = header_icon_cy()
      if UI.dl_id and detail.id == UI.dl_id then
        draw_progress_ring(gg, W - SIDE - 20, cy)
      elseif F.has_check(detail.id) then
        draw_icon(gg, 'check', W - SIDE - 20, cy)
      elseif detail.epub then
        draw_icon(gg, 'download', W - SIDE - 20, cy)
      end
    end
    if screen == 'list' or screen == 'topics' then
      draw_rows(gg)
    elseif screen == 'detail' then
      draw_detail(gg)
    elseif screen == 'done' then
      draw_done(gg)
    elseif screen == 'settings' then
      draw_settings(gg)
    end
    status_watch()
    draw_page_indicator(gg)
    build_buttons()
    draw_buttons(gg)
    draw_popup(gg)
  end)
  if not ok then
    F.reset_flags()
    pcall(function()
      gg:text(8, H - 60, fit('draw ERR ' .. tostring(e), 'small',
        W - 16), { font = font('small') })
    end)
  end
end

------------------------------------------------------------------ input
local function sub_back()
  if UI.dl_id then
    status = 'Download in progress - wait for it to finish.'
    return true
  end
  F.bump_gen()
  F.cancel_pending()
  UI.loading = nil
  if screen == 'detail' then
    detail = nil
    screen = 'list'
    F.gc()
    return true
  elseif screen == 'done' then
    screen = 'list'
    return true
  end
  return false
end

local function goto_ui_page(target)
  local page, count = page_info()
  if not page then return end
  if target < 1 then return end
  if target > count then target = count end
  if screen == 'topics' then
    topics_page = target
  elseif screen == 'list' then
    fetch_chunk(target)
  end
end

local function page_step(delta)
  if UI.dl_id then return end
  local page, count = page_info()
  if not page then return end
  goto_ui_page(page + delta)
end

local function in_rect(x, y, r)
  return r and x >= r.x and x < r.x + r.w
    and y >= r.y and y < r.y + r.h
end

local function tap(x, y)
  local P = popup_layout()
  if P and P.close and in_rect(x, y, P.close) then
    status = nil
    UI.retry, UI.retry_status = nil, nil
    return
  end
  if P and not P.busy and in_rect(x, y, P) then
    -- tap on the popup body: retry the failed list query if
    -- this popup is the one that offered it, else just swallow
    -- the tap so it cannot hit a row behind the popup
    if UI.retry and status == UI.retry_status then
      local retry_fn = UI.retry
      status = nil
      UI.retry, UI.retry_status = nil, nil
      retry_fn()
    end
    return
  end
  if P and P.busy and not UI.dl_id then return end
  if UI.dl_id then return end  -- downloading: ring/popup showing
  -- header back / download
  if F.is_sub() and x < SIDE + C.HEAD_BACK_W
      and y < header_bottom() then
    sub_back()
    return
  end
  if screen == 'detail' and detail and y < header_bottom()
      and x >= W - SIDE - 42 then
    start_download(detail)
    return
  end
  -- pagination strip
  local L2 = page_layout()
  if L2 and y >= F.page_strip_y() - 8
      and y < F.page_strip_y() + C.PAGE_H + 8 then
    if x < L2.jump_prev_edge then
      UI.flash = { screen = screen, kind = 'jump_prev' }
      goto_ui_page(1)
    elseif x < L2.label_x - C.PAGE_GAP / 2 then
      UI.flash = { screen = screen, kind = 'prev' }
      page_step(-1)
    elseif x > L2.label_x + L2.label_w + C.PAGE_GAP / 2
        and x < L2.jump_next_edge then
      UI.flash = { screen = screen, kind = 'next' }
      page_step(1)
    elseif x >= L2.jump_next_edge then
      UI.flash = { screen = screen, kind = 'jump_next' }
      goto_ui_page(L2.count)
    end
    return
  end
  -- bottom nav
  build_buttons()
  if y >= BTN_Y and #buttons > 0 then
    local slot = W / #buttons
    local idx = math.floor(x / slot) + 1
    if buttons[idx] then buttons[idx][2]() end
    return
  end
  -- content
  if screen == 'list' or screen == 'topics' then
    local top = list_top()
    if y < top or y >= list_bottom() then return end
    local idx = math.floor((y - top) / C.ROW_H)
    if screen == 'topics' then
      local t = TOPICS[(topics_page - 1) * rows_per_page() + idx + 1]
      if t then load_list('topic', t[1], t[2], 1) end
      return
    end
    local b = visible_items()[idx + 1]
    if not b then return end
    if x >= W - SIDE - 50 then
      start_download(b)
    else
      detail = b
      screen = 'detail'
    end
  elseif screen == 'detail' and detail then
    if in_rect(x, y, detail_layout().btn) then
      start_download(detail)
    end
  elseif screen == 'settings' then
    local rows = settings_layout()
    for _, r in ipairs(rows) do
      if y >= r.y and y < r.y + r.h and r.kind == 'folder' then
        UI.folder = r.name
        save_config()
        status = 'EPUBs will save to ' .. r.name .. '.'
        return
      end
    end
  elseif screen == 'done' then
    if in_rect(x, y, done_layout().exit) then
      pcall(function() ctx:quit() end)
    end
  end
end

function on_input(c, ev)
  UI.flash = nil
  local handled = true
  local ok, e = pcall(function()
    if type(ev) ~= 'table' then return end
    if ev.type == 'pointer' then
      local g = ev.gesture
      if ev.phase == 'down' then UI.touch_down_y = ev.y end
      if g == 'swipe_left' then
        if ev.phase == 'up' then page_step(1) end
      elseif g == 'swipe_up' then
        if ev.phase == 'up' then
          if UI.touch_down_y and UI.touch_down_y >= PAGE_Y
              and F.is_sub() then
            sub_back()
          else
            page_step(1)
          end
        end
      elseif g == 'swipe_right' or g == 'swipe_down' then
        if ev.phase == 'up' then page_step(-1) end
      elseif ev.phase == 'up' then
        tap(ev.x or 0, ev.y or 0)
      end
      if ev.phase == 'up' then UI.touch_down_y = nil end
    elseif ev.type == 'key' then
      if ev.phase ~= 'up' and ev.phase ~= nil then return end
      local k = ev.key
      if k == 'back' then
        if F.is_sub() then sub_back() else handled = false end
      elseif k == 'right' or k == 'down' then
        page_step(1)
      elseif k == 'left' or k == 'up' then
        page_step(-1)
      end
    end
  end)
  if not ok then
    F.reset_flags()
    status = 'Error: ' .. short(e, 60)
  end
  refresh()
  return handled
end

function on_load(c)
  local ok, e = pcall(function()
    load_config()
    F.load_downloads()
    load_list('popular', 'Popular', nil, 1)
  end)
  if not ok then status = 'Error: ' .. short(e, 60) end
end

function on_leave()
  pcall(function() ctx.net:keep_wifi(1) end)
end
