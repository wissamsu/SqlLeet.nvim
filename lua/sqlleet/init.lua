local M = {}

local source = debug.getinfo(1, "S").source:sub(2)
local plugin_root = vim.fn.fnamemodify(vim.fn.resolve(source), ":h:h:h")

local data_dir = vim.fn.stdpath("data") .. "/sqlleet"
local state_dir = vim.fn.stdpath("state") .. "/sqlleet"
local py_dir = plugin_root .. "/python"
local catalog_path = data_dir .. "/catalog.json"
local progress_path = data_dir .. "/progress.json"

M._catalog = nil
M._progress = nil
M._current = nil
M._syncing = false

local function notify(msg, level)
  vim.notify("[sqlleet] " .. msg, level or vim.log.levels.INFO)
end

local function py()
  local p = vim.fn.exepath("python3")
  if p == "" then
    notify("python3 not found in PATH (required for the SQLite runner)", vim.log.levels.ERROR)
  end
  return p
end

local function read_json(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local t = f:read("*a")
  f:close()
  local ok, v = pcall(vim.json.decode, t)
  return ok and v or nil
end

local function write_json(path, v)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  local f = assert(io.open(path, "w"))
  f:write(vim.json.encode(v))
  f:close()
end

function M._progress_load()
  if M._progress then return M._progress end
  M._progress = read_json(progress_path) or {}
  return M._progress
end

local function progress_save()
  write_json(progress_path, M._progress)
end

local function prog(id)
  local pr = M._progress_load()
  pr[id] = pr[id] or {}
  return pr[id]
end

local function run_py(args, payload, cb)
  local python = py()
  if python == "" then return cb({ error = "python3 not found" }) end
  local out = {}
  local chan = vim.fn.jobstart(vim.list_extend({ python, py_dir .. "/" .. args[1] }, vim.list_slice(args, 2)), {
    on_stdout = function(_, d) vim.list_extend(out, d) end,
    on_exit = function(_, code)
      local text = table.concat(out, "\n")
      local ok, v = pcall(vim.json.decode, text)
      if not ok then
        return cb({ error = ("runner failed (exit %d): %s"):format(code, text:sub(1, 300)) })
      end
      cb(v)
    end,
    stdin = "pipe",
  })
  if chan <= 0 then return cb({ error = "failed to start runner" }) end
  vim.fn.chansend(chan, vim.json.encode(payload))
  vim.fn.chanclose(chan, "stdin")
end

function M.sync(cb)
  if M._syncing then return notify("sync already running") end
  vim.fn.mkdir(data_dir, "p")
  M._syncing = true
  notify("syncing catalog from github.com/heroldben/sql-practice-ide ...")
  local out = {}
  vim.fn.jobstart({ py(), py_dir .. "/sync.py", catalog_path }, {
    on_stdout = function(_, d) vim.list_extend(out, d) end,
    on_stderr = function(_, d)
      for _, l in ipairs(d) do if l ~= "" then notify(l) end end
    end,
    on_exit = function(_, code)
      M._syncing = false
      M._catalog = nil
      if code ~= 0 then return notify("sync failed (see :messages)", vim.log.levels.ERROR) end
      local ok, v = pcall(vim.json.decode, table.concat(out, "\n"))
      if ok and v.ok then
        notify(("synced %d problems verified on SQLite"):format(v.problems))
        if cb then cb(M.catalog()) end
      end
    end,
  })
end

local DIFF_ORDER = { easy = 1, medium = 2, hard = 3 }
local SOURCE_ORDER = { leetcode = 1, datalemur = 2, stratascratch = 3 }

function M.catalog()
  if not M._catalog then
    M._catalog = read_json(catalog_path)
    if M._catalog then
      table.sort(M._catalog.problems, function(a, b)
        local da, db = DIFF_ORDER[a.difficulty] or 9, DIFF_ORDER[b.difficulty] or 9
        if da ~= db then return da < db end
        local sa, sb = SOURCE_ORDER[a.source] or 9, SOURCE_ORDER[b.source] or 9
        if sa ~= sb then return sa < sb end
        local na = tonumber(a.id:match("%-(%d+)%-")) or 999999
        local nb = tonumber(b.id:match("%-(%d+)%-")) or 999999
        if na ~= nb then return na < nb end
        return a.title < b.title
      end)
      for i, p in ipairs(M._catalog.problems) do p.num = i end
    end
  end
  return M._catalog and M._catalog.problems or nil
end

local function define_hl()
  local links = {
    SqlLeetTitle = "Title",
    SqlLeetHeading = "Title",
    SqlLeetTableName = "Identifier",
    SqlLeetTableHeader = "String",
    SqlLeetMeta = "Comment",
    SqlLeetDim = "Comment",
    SqlLeetNum = "LineNr",
    SqlLeetEasy = "DiagnosticOk",
    SqlLeetMedium = "DiagnosticWarn",
    SqlLeetHard = "DiagnosticError",
    SqlLeetOk = "DiagnosticOk",
    SqlLeetBad = "DiagnosticError",
    SqlLeetSolved = "DiagnosticOk",
    SqlLeetPeeked = "DiagnosticWarn",
  }
  for name, target in pairs(links) do
    vim.api.nvim_set_hl(0, name, { link = target, default = true })
  end
end

local function ensure_catalog(cb)
  local problems = M.catalog()
  if problems then return cb(problems) end
  M.sync(function(p) if p then cb(p) end end)
end

local SOURCE = { leetcode = "LC", datalemur = "DL", stratascratch = "SS" }

local function mark(p)
  local pr = prog(p.id)
  if pr.solved then return "✓" end
  if pr.peeked then return "◐" end
  if pr.attempts and pr.attempts > 0 then return "•" end
  return " "
end

local function fmt_item(p)
  local parts, segs, pos = {}, {}, 0
  local function add(text, group)
    parts[#parts + 1] = text
    if group then segs[#segs + 1] = { pos, pos + #text, group } end
    pos = pos + #text
  end
  local pr = prog(p.id)
  add(mark(p), pr.solved and "SqlLeetSolved" or pr.peeked and "SqlLeetPeeked" or nil)
  add(" ")
  add(("#%03d "):format(p.num or 0), "SqlLeetNum")
  add(string.format("%-6s ", p.difficulty), "SqlLeet" .. p.difficulty:sub(1, 1):upper() .. p.difficulty:sub(2))
  add(string.format("%-38s ", p.title:sub(1, 38)))
  add((" [%s] "):format(SOURCE[p.source] or p.source), "SqlLeetDim")
  add(table.concat(p.topics or {}, ","), "SqlLeetDim")
  return table.concat(parts), segs
end

local function fuzzy_match(q, s)
  if q == "" then return true end
  q, s = q:lower(), s:lower()
  local qi = 1
  for i = 1, #s do
    if s:sub(i, i) == q:sub(qi, qi) then
      qi = qi + 1
      if qi > #q then return true end
    end
  end
  return false
end

function M.list()
  ensure_catalog(function(problems)
    local solved = 0
    for _, p in ipairs(problems) do if prog(p.id).solved then solved = solved + 1 end end
    local filled = #problems > 0 and math.floor(10 * solved / #problems) or 0
    local bar = string.rep("█", filled) .. string.rep("░", 10 - filled)

    local buf = vim.api.nvim_create_buf(false, true)
    local width = math.floor(vim.o.columns * 0.82)
    local height = math.min(30, math.floor(vim.o.lines * 0.7))
    local win = vim.api.nvim_open_win(buf, true, {
      relative = "editor", width = width, height = height,
      row = math.floor((vim.o.lines - height) / 2), col = math.floor((vim.o.columns - width) / 2),
      style = "minimal", border = "rounded",
      title = (" SQLLeet %s %d/%d solved "):format(bar, solved, #problems), title_pos = "center",
      footer = "  type to filter · ↑↓/Ctrl-n/p move · Enter open · Esc close  ", footer_pos = "center",
    })
    vim.bo[buf].filetype = "sqlleet"
    vim.bo[buf].buftype = "nofile"
    vim.wo[win].wrap = false

    local sel, items, ns = 1, {}, vim.api.nvim_create_namespace("sqlleet_picker")
    local pns = vim.api.nvim_create_namespace("sqlleet_prompt")
    local rendering = false
    local last_prompt = nil

    local function draw_prompt()
      vim.api.nvim_buf_clear_namespace(buf, pns, 0, -1)
      vim.api.nvim_buf_set_extmark(buf, pns, 0, 0,
        { virt_text = { { "> " } }, virt_text_pos = "inline", priority = 10 })
    end

    local function render()
      rendering = true
      local prompt = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
      last_prompt = prompt
      local q = prompt
      items = vim.tbl_filter(function(p)
        return fuzzy_match(q, p.title .. " " .. tostring(p.num or "") .. " " .. p.id
          .. " " .. p.difficulty .. " " .. table.concat(p.topics or {}, " "))
      end, problems)
      sel = math.min(math.max(sel, 1), math.max(#items, 1))
      local avail = math.max(vim.api.nvim_win_get_height(win) - 2, 1)
      local first = 1
      if #items > avail then
        first = math.min(math.max(sel - math.floor(avail / 2), 1), #items - avail + 1)
      end
      local last = math.min(#items, first + avail - 1)
      local lines = { prompt, "" }
      local all_segs = {}
      for i = first, last do
        local text, segs = fmt_item(items[i])
        lines[#lines + 1] = text
        all_segs[#all_segs + 1] = { i - first + 2, segs }
      end
      if #items == 0 then lines[#lines + 1] = "  (no problems match)" end
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
      draw_prompt()
      for _, entry in ipairs(all_segs) do
        local row, segs = entry[1], entry[2]
        for _, s in ipairs(segs) do
          pcall(vim.api.nvim_buf_set_extmark, buf, ns, row, s[1],
            { end_col = s[2], hl_group = s[3], priority = 10 })
        end
      end
      if items[sel] then
        local row = sel - first + 2
        vim.api.nvim_buf_set_extmark(buf, ns, row, 0,
          { end_row = row + 1, hl_group = "Visual", priority = 1 })
      end
      vim.api.nvim_win_set_cursor(win, { 1, #prompt })
      rendering = false
    end

    local function close()
      vim.schedule(function()
        vim.cmd("stopinsert")
        if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
      end)
    end
    local function confirm()
      local p = items[sel]
      vim.schedule(function()
        vim.cmd("stopinsert")
        if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
        if p then M.open(p) end
      end)
    end
    local function move(d)
      sel = math.min(math.max(sel + d, 1), math.max(#items, 1))
      vim.schedule(function() render() end)
    end

    local map = function(mode, lhs, fn)
      vim.keymap.set(mode, lhs, fn, { buffer = buf, silent = true, nowait = true })
    end
    local imap = function(lhs, fn)
      vim.keymap.set("i", lhs, fn, { buffer = buf, silent = true, nowait = true, expr = true })
    end
    imap("<Down>", function() move(1) return "<Ignore>" end)
    imap("<Up>", function() move(-1) return "<Ignore>" end)
    imap("<C-n>", function() move(1) return "<Ignore>" end)
    imap("<C-p>", function() move(-1) return "<Ignore>" end)
    map("i", "<CR>", confirm)
    map("i", "<Esc>", close)
    map("n", "<Down>", function() move(1) end)
    map("n", "<Up>", function() move(-1) end)
    map("n", "<C-n>", function() move(1) end)
    map("n", "<C-p>", function() move(-1) end)
    map("n", "j", function() move(1) end)
    map("n", "k", function() move(-1) end)
    map("n", "gg", function() sel = 1 render() end)
    map("n", "G", function() sel = #items render() end)
    map("n", "<CR>", confirm)
    map("n", "q", close)
    map("n", "<Esc>", close)

    vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
      buffer = buf,
      callback = function()
        if rendering then return end
        local prompt = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
        if prompt == last_prompt then
          draw_prompt()
          return
        end
        sel = 1
        render()
      end,
    })

    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "", "" })
    render()
    vim.cmd("startinsert")
  end)
end

local function wrap(text, w)
  local lines = {}
  for para in (text .. "\n"):gmatch("(.-)\n") do
    local cur = ""
    for word in para:gmatch("%S+") do
      if #cur + #word + 1 > w and cur ~= "" then
        lines[#lines + 1] = cur
        cur = word
      else
        cur = cur == "" and word or (cur .. " " .. word)
      end
    end
    if cur ~= "" then lines[#lines + 1] = cur end
    lines[#lines + 1] = ""
  end
  return lines
end

local function solution_path(id)
  return state_dir .. "/solutions/" .. id .. ".sql"
end

local function render_result(lines, opts)
  opts = opts or {}
  local cur = M._current
  if not cur or not vim.api.nvim_buf_is_valid(cur.res_buf) then return end
  vim.bo[cur.res_buf].modifiable = true
  vim.api.nvim_buf_set_lines(cur.res_buf, 0, -1, false, lines)
  vim.bo[cur.res_buf].modifiable = false
  local ns = vim.api.nvim_create_namespace("sqlleet_result")
  vim.api.nvim_buf_clear_namespace(cur.res_buf, ns, 0, -1)
  local function mark(lnum, c0, c1, group)
    if not group or lnum < 0 or lnum >= #lines then return end
    pcall(vim.api.nvim_buf_set_extmark, cur.res_buf, ns, lnum, c0,
      { end_col = c1, hl_group = group, priority = 10 })
  end
  if opts.hl then mark(0, 0, #(lines[1] or ""), opts.hl) end
  for lnum, group in pairs(opts.line_hls or {}) do
    mark(lnum, 0, #(lines[lnum + 1] or ""), group)
  end
  for lnum, segs in pairs(opts.cells or {}) do
    for _, s in ipairs(segs) do mark(lnum, s[1], s[2], s[3]) end
  end
end

local function table_lines(cols, rows, limit)
  limit = limit or 100
  if not cols or #cols == 0 then return { "  (no columns)" }, 0 end
  local function cell(v)
    local s = v == nil and "NULL" or tostring(v)
    if #s > 28 then s = s:sub(1, 27) .. "…" end
    return s
  end
  rows = rows or {}
  local widths, cells = {}, {}
  for i, c in ipairs(cols) do widths[i] = #cell(c) end
  local shown = math.min(#rows, limit)
  for ri = 1, shown do
    cells[ri] = {}
    for i, v in ipairs(rows[ri]) do
      local s = cell(v)
      cells[ri][i] = s
      widths[i] = math.max(widths[i] or 0, #s)
    end
  end
  local function row_line(vals)
    local parts = {}
    for i = 1, #cols do
      local v = vals[i] or ""
      parts[i] = v .. string.rep(" ", (widths[i] or 0) - #v)
    end
    return "  " .. table.concat(parts, " | ")
  end
  local lines = { row_line(vim.tbl_map(cell, cols)) }
  lines[#lines + 1] = "  " .. table.concat(vim.tbl_map(function(w) return string.rep("-", w) end, widths), "-+-")
  for ri = 1, shown do lines[#lines + 1] = row_line(cells[ri]) end
  if #rows == 0 then lines[#lines + 1] = "  (no rows)" end
  local starts, pos = {}, 2
  for i = 1, #cols do
    starts[i] = pos
    pos = pos + widths[i] + 3
  end
  return lines, #rows - shown, {
    starts = starts,
    widths = widths,
    cells = cells,
    header = vim.tbl_map(cell, cols),
    row_start = 2,
  }
end

local function fmt_run(res)
  local cols, rows = res.columns or {}, res.rows or {}
  local cmp = res.compare
  local summary, summary_hl
  if cmp and not cmp.columns_match then
    summary = ("✗ columns differ — expected: %s"):format(table.concat(cmp.expected_columns or {}, ", "))
    summary_hl = "SqlLeetBad"
  elseif cmp then
    local expected_count = cmp.expected_count or 0
    if cmp.matched == #rows and cmp.matched == expected_count then
      summary = ("✓ output matches expected (case 1, %d rows)"):format(#rows)
      summary_hl = "SqlLeetOk"
    else
      summary = ("✗ output differs — %d/%d rows correct, expected %d"):format(cmp.matched, #rows, expected_count)
      summary_hl = "SqlLeetBad"
    end
  else
    summary = ("columns: %s   (%d rows%s)"):format(table.concat(cols, ", "), #rows,
      res.truncated and ", truncated" or "")
    summary_hl = "SqlLeetDim"
  end

  local tlines, omitted, meta = table_lines(cols, rows, 100)
  local lines = { summary }
  vim.list_extend(lines, tlines)
  if omitted > 0 then lines[#lines + 1] = ("  … (+%d more rows)"):format(omitted) end

  local hls, cells = { [0] = summary_hl }, {}
  if meta then
    local offset = 1
    hls[offset + 1] = "SqlLeetDim"
    if cmp then
      local segs = {}
      for i, text in ipairs(meta.header) do
        segs[#segs + 1] = { meta.starts[i], meta.starts[i] + #text,
          cmp.columns_match and "SqlLeetOk" or "SqlLeetBad" }
      end
      cells[offset] = segs
      for ri = 1, #meta.cells do
        local ok_row = cmp.cell_ok and cmp.cell_ok[ri]
        if ok_row then
          local row_segs = {}
          for i, text in ipairs(meta.cells[ri]) do
            row_segs[#row_segs + 1] = { meta.starts[i], meta.starts[i] + #text,
              ok_row[i] and "SqlLeetOk" or "SqlLeetBad" }
          end
          cells[offset + meta.row_start + ri - 1] = row_segs
        end
      end
    else
      hls[offset] = "SqlLeetTableHeader"
    end
  end
  return lines, { line_hls = hls, cells = cells }
end

local function current_sql()
  local cur = M._current
  if not cur then return nil end
  return table.concat(vim.api.nvim_buf_get_lines(cur.sol_buf, 0, -1, false), "\n")
end

function M.run()
  local cur = M._current
  if not cur then return notify("no active problem", vim.log.levels.WARN) end
  render_result({ "running..." }, { hl = "SqlLeetDim" })
  local exp = cur.problem.expected and cur.problem.expected[1]
  run_py({ "run.py", "run" }, {
    schemaSQL = cur.problem.schemaSQL,
    seedSQL = cur.problem.cases[1],
    sql = current_sql(),
    expected = exp,
    ordered = cur.problem.ordered or false,
  }, function(res)
    if res.error then
      render_result({ "✗ " .. res.error }, { hl = "DiagnosticError" })
    else
      local lines, opts = fmt_run(res)
      render_result(lines, opts)
    end
  end)
end

function M.submit()
  local cur = M._current
  if not cur then return notify("no active problem", vim.log.levels.WARN) end
  render_result({ "submitting..." }, { hl = "SqlLeetDim" })
  run_py({ "run.py", "check" }, { problem = cur.problem, sql = current_sql() }, function(res)
    local pr = prog(cur.problem.id)
    pr.attempts = (pr.attempts or 0) + 1
    if res.error then
      progress_save()
      return render_result({ "✗ " .. res.error }, { hl = "DiagnosticError" })
    end
    if res.ok then
      pr.solved = true
      progress_save()
      render_result({ ("✓ Passed all %d cases"):format(res.total) }, { hl = "SqlLeetOk" })
      notify(("solved: %s"):format(cur.problem.title))
    else
      progress_save()
      local lines = { ("✗ %d/%d cases passed"):format(res.passed or 0, res.total or 0) }
      local hls = { [0] = "SqlLeetBad" }
      for _, c in ipairs(res.cases or {}) do
        if c.ok then
          lines[#lines + 1] = ("  ✓ case %d/%d passed"):format(c.case, res.total)
          hls[#lines - 1] = "SqlLeetOk"
        else
          lines[#lines + 1] = ("  ✗ case %d/%d failed"):format(c.case, res.total)
          hls[#lines - 1] = "SqlLeetBad"
          for l in ((c.detail or ""):gsub("\r", "")):gmatch("[^\n]+") do
            lines[#lines + 1] = "      " .. l
            hls[#lines - 1] = "SqlLeetDim"
          end
        end
      end
      render_result(lines, { line_hls = hls })
    end
  end)
end

function M.reveal()
  local cur = M._current
  if not cur then return notify("no active problem", vim.log.levels.WARN) end
  if vim.fn.confirm("Show the reference solution? (marks problem as peeked)", "&Yes\n&No", 2) ~= 1 then return end
  prog(cur.problem.id).peeked = true
  progress_save()
  local lines = { "reference solution (SQLite-dialect):" }
  for l in (cur.problem.solutionSQL or ""):gmatch("[^\n]*") do lines[#lines + 1] = l end
  render_result(lines, { hl = "Title" })
end

local function render_desc(p, desc_buf, tables)
  if not vim.api.nvim_buf_is_valid(desc_buf) then return end
  local lines, hls = {}, {}
  local function add(text, group, c0, c1)
    lines[#lines + 1] = text
    if group then hls[#hls + 1] = { #lines - 1, c0 or 0, c1 or #text, group } end
  end
  local function add_table(cols, rows, limit)
    local tl, omitted = table_lines(cols, rows, limit)
    add(tl[1], "SqlLeetTableHeader")
    add(tl[2] or "", "SqlLeetDim")
    for i = 3, #tl do add(tl[i]) end
    if omitted > 0 then add(("  … (+%d more rows)"):format(omitted), "SqlLeetDim") end
  end

  add(("#%d  %s"):format(p.num or 0, p.title), "SqlLeetTitle")
  add("")
  local meta = ("%s · %s · topics: %s%s"):format(p.difficulty, SOURCE[p.source] or p.source,
    table.concat(p.topics or {}, ", "), p.premium and " · premium-origin" or "")
  add(meta, "SqlLeetMeta")
  hls[#hls] = { #lines - 1, 0, #p.difficulty, "SqlLeet" .. p.difficulty:sub(1, 1):upper() .. p.difficulty:sub(2) }
  add("")
  for _, l in ipairs(wrap(p.description, 72)) do add(l) end
  local exp = p.expected and p.expected[1]
  add(("Return columns: %s%s"):format(exp and table.concat(exp.columns, ", ") or "?",
    p.ordered and "  (row order matters)" or "  (any row order)"), "SqlLeetMeta")
  add("")
  add("## Example tables", "SqlLeetHeading")
  if tables == nil then
    add("  loading…", "SqlLeetDim")
  elseif tables.error then
    add("  (could not render tables: " .. tostring(tables.error) .. ")", "DiagnosticError")
  else
    for _, t in ipairs(tables) do
      add("")
      add(("%s%s"):format(t.name, t.truncated and "  …" or ""), "SqlLeetTableName")
      add_table(t.columns, t.rows, 10)
    end
  end
  add("")
  add("## Expected output (case 1)", "SqlLeetHeading")
  if exp then add_table(exp.columns, exp.rows, 15) end
  add("")
  add("## Schema (SQL)", "SqlLeetHeading")
  for l in (p.schemaSQL .. "\n"):gmatch("(.-)\n") do add(l, "SqlLeetDim") end

  vim.bo[desc_buf].modifiable = true
  vim.api.nvim_buf_set_lines(desc_buf, 0, -1, false, lines)
  vim.bo[desc_buf].modifiable = false
  local ns = vim.api.nvim_create_namespace("sqlleet_desc")
  vim.api.nvim_buf_clear_namespace(desc_buf, ns, 0, -1)
  for _, h in ipairs(hls) do
    pcall(vim.api.nvim_buf_set_extmark, desc_buf, ns, h[1], h[2], { end_col = h[3], hl_group = h[4] })
  end
end

function M.open(p)
  local path = solution_path(p.id)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  if vim.fn.filereadable(path) == 0 then
    local f = assert(io.open(path, "w"))
    f:write("SELECT\n")
    f:close()
  else
    local lines = vim.fn.readfile(path)
    if lines[3] and lines[3]:match("^%-%- :w runs case 1") then
      vim.fn.writefile(vim.list_slice(lines, lines[4] == "" and 5 or 4), path)
    end
  end

  vim.cmd("tabnew")
  local tab = vim.api.nvim_get_current_tabpage()
  local desc_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(0, desc_buf)
  vim.bo[desc_buf].filetype = "markdown"
  vim.bo[desc_buf].buftype = "nofile"
  vim.bo[desc_buf].bufhidden = "wipe"
  local desc_win = vim.api.nvim_get_current_win()
  render_desc(p, desc_buf, nil)
  run_py({ "run.py", "preview" }, { schemaSQL = p.schemaSQL, seedSQL = p.cases[1] }, function(res)
    render_desc(p, desc_buf, res.error and { error = res.error } or res.tables)
  end)
  vim.cmd("vertical resize 55")

  vim.cmd("belowright vsplit " .. vim.fn.fnameescape(path))
  local sol_buf = vim.api.nvim_get_current_buf()
  vim.bo[sol_buf].filetype = "sql"
  local sol_win = vim.api.nvim_get_current_win()
  vim.cmd("belowright split")
  local res_win = vim.api.nvim_get_current_win()
  local res_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(0, res_buf)
  vim.api.nvim_buf_set_name(res_buf, "sqlleet://result/" .. p.id)
  vim.bo[res_buf].filetype = "sqlleet-result"
  vim.bo[res_buf].buftype = "nofile"
  vim.bo[res_buf].bufhidden = "wipe"
  vim.cmd("resize 10")

  M._current = {
    problem = p,
    tab = tab,
    wins = { [desc_win] = true, [sol_win] = true, [res_win] = true },
    sol_buf = sol_buf,
    res_buf = res_buf,
    desc_buf = desc_buf,
  }
  vim.api.nvim_buf_set_lines(res_buf, 0, -1, false,
    { ("— #%d %s · :w runs · <leader>ss submit · <leader>sl solution"):format(p.num or 0, p.title) })

  local map = function(lhs, fn)
    vim.keymap.set("n", lhs, fn, { buffer = sol_buf, silent = true, desc = "SQLLeet " .. lhs })
  end
  map("<leader>sr", M.run)
  map("<leader>ss", M.submit)
  map("<leader>sl", M.reveal)
  vim.api.nvim_create_autocmd("BufWritePost", {
    buffer = sol_buf,
    callback = function() M.run() end,
  })
  vim.keymap.set({ "n", "i" }, "<C-s>", "<cmd>w<CR>",
    { buffer = sol_buf, silent = true, desc = "SQLLeet: save + run" })
  vim.cmd("wincmd p")
end

function M.random()
  ensure_catalog(function(problems)
    M.open(problems[math.random(#problems)])
  end)
end

function M.next_unsolved()
  ensure_catalog(function(problems)
    for _, p in ipairs(problems) do
      if not prog(p.id).solved then return M.open(p) end
    end
    notify("all problems solved 🎉")
  end)
end

function M.setup()
  define_hl()
  vim.api.nvim_create_autocmd("ColorScheme", { callback = define_hl })

  local session_group = vim.api.nvim_create_augroup("SqlLeetSession", { clear = true })

  local function close_session(cur)
    if cur.closing then return end
    cur.closing = true
    local tab = cur.tab
    vim.schedule(function()
      if tab and vim.api.nvim_tabpage_is_valid(tab) then
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
          pcall(vim.api.nvim_win_close, win, true)
        end
      end
      if M._current == cur then M._current = nil end
    end)
  end

  vim.api.nvim_create_autocmd("WinClosed", {
    group = session_group,
    callback = function(args)
      local cur = M._current
      if cur and cur.wins[tonumber(args.match)] then close_session(cur) end
    end,
  })

  vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
    group = session_group,
    callback = function(args)
      local cur = M._current
      if cur and (args.buf == cur.sol_buf or args.buf == cur.res_buf or args.buf == cur.desc_buf) then
        close_session(cur)
      end
    end,
  })

  vim.api.nvim_create_user_command("SQLLeet", function(o)
    local a = (o.args or ""):lower()
    if a == "sync" then M.sync()
    elseif a == "random" then M.random()
    elseif a == "next" then M.next_unsolved()
    else M.list() end
  end, { nargs = "?", desc = "SQLLeet: list / random / next / sync" })
  vim.api.nvim_create_user_command("SQLLeetList", M.list, { desc = "SQLLeet: problem list" })
  vim.api.nvim_create_user_command("SQLLeetRandom", M.random, { desc = "SQLLeet: random problem" })
  vim.api.nvim_create_user_command("SQLLeetNext", M.next_unsolved, { desc = "SQLLeet: next unsolved problem" })
  vim.api.nvim_create_user_command("SQLLeetSync", function() M.sync() end, { desc = "SQLLeet: re-sync catalog" })
  vim.api.nvim_create_user_command("SQLLeetRun", M.run, { desc = "SQLLeet: run query (case 1)" })
  vim.api.nvim_create_user_command("SQLLeetSubmit", M.submit, { desc = "SQLLeet: submit (all cases)" })
end

return M
