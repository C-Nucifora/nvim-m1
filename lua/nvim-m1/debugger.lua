--- Read-only trace playback via the owning m1-lsp client.
local ui = require("nvim-m1.interactive")
local project = require("nvim-m1.project")
local trace = require("nvim-m1.trace")
local api = vim.api
local uv = vim.uv or vim.loop
local M = {}
local method = "m1/debugTrace"
local ns = api.nvim_create_namespace("nvim-m1.debugger")
local marks, sessions = {}, {}

local function owner(prj)
  local matches = {}
  for _, client in
    ipairs(vim.lsp.get_clients({ name = require("nvim-m1.lsp").client_name }))
  do
    if project.owns(client, prj) then
      table.insert(matches, client)
    end
  end
  if #matches ~= 1 then
    error("Open a script with one m1-lsp server for the selected project.", 0)
  end
  local client = matches[1]
  if
    vim.tbl_get(client.server_capabilities, "experimental", "m1TraceDebugger") ~= true
  then
    error(
      "Set server_path to m1-lsp with m1TraceDebugger and restart it. :M1Simulation still provides hover values.",
      0
    )
  end
  return client
end

function M.breakpoint(condition)
  local buf = api.nvim_get_current_buf()
  if not api.nvim_buf_get_name(buf):lower():match("%.m1scr$") then
    vim.notify("Open a saved M1 script to set a breakpoint.", vim.log.levels.WARN)
    return
  end
  local line = api.nvim_win_get_cursor(0)[1] - 1
  for _, point in
    ipairs(api.nvim_buf_get_extmarks(buf, ns, { line, 0 }, { line, -1 }, {}))
  do
    api.nvim_buf_del_extmark(buf, ns, point[1])
    marks[buf][point[1]] = nil
    return
  end
  if not marks[buf] then
    marks[buf] = {}
    api.nvim_create_autocmd("BufWipeout", {
      buffer = buf,
      once = true,
      callback = function()
        marks[buf] = nil
      end,
    })
  end
  local id = api.nvim_buf_set_extmark(
    buf,
    ns,
    line,
    0,
    { sign_text = "●", sign_hl_group = "DiagnosticError", right_gravity = false }
  )
  marks[buf][id] = condition or ""
end

local function breakpoints(client, conditions)
  local result = {}
  for _, text in ipairs(conditions) do
    table.insert(result, { condition = text })
  end
  for buf, points in pairs(marks) do
    if api.nvim_buf_is_loaded(buf) then
      local dir = vim.fs.dirname(api.nvim_buf_get_name(buf))
      local prj = project.find_project(dir)
      if project.owns(client, prj) then
        for _, point in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, {})) do
          local text = points[point[1]]
          table.insert(result, {
            uri = vim.uri_from_bufnr(buf),
            line = point[2],
            condition = text ~= "" and text or nil,
          })
        end
      end
    end
  end
  return result
end

local function request(client, params)
  if not vim.lsp.get_client_by_id(client.id) then
    error("The server restarted. Reopen the trace.", 0)
  end
  local response, message = coroutine.yield(function(done)
    local function finish(err, result)
      done(result, err and err.message)
    end
    local ok
    if vim.fn.has("nvim-0.11") == 1 then
      ok = client:request(method, params, finish)
    else
      ok = client.request(method, params, finish)
    end
    if not ok then
      done(nil, "Could not send a trace request.")
    end
  end)
  if message then
    error(message, 0)
  end
  return response
end

local function selected_path(name, cwd, title)
  if name and name ~= "" then
    return vim.fs.normalize(
      vim.fn.fnamemodify(name:gsub("\\ ", " "), ":p"),
      { expand_env = false }
    )
  end
  return ui.file(title, cwd)
end

local function source_file(client, uri)
  if not uri:match("^file:") then
    return
  end
  local path = vim.uri_to_fname(uri)
  if
    path:lower():match("%.m1scr$")
    and project.owns(client, project.find_project(vim.fs.dirname(path)))
  then
    return path
  end
end

local function revision(path)
  local stat = path and uv.fs_stat(path)
  if stat and stat.type == "file" then
    return { stat.dev, stat.ino, stat.size, stat.mtime, stat.ctime }
  end
end

-- Several calculations can refer to the same saved script. Record it once
-- per view, including a failed lookup so a later file can't inherit its range.
local function source_revisions(client, events)
  local revisions = {}
  for _, event in ipairs(events) do
    local loc = event.location
    if type(loc) == "table" and revisions[loc.uri] == nil then
      revisions[loc.uri] = revision(source_file(client, loc.uri)) or false
    end
  end
  return revisions
end

local function start(client, state, failure)
  local source_win = api.nvim_get_current_win()
  local view, targets, revisions, buf
  local function load(candidate, advance)
    local result = request(client, {
      project = candidate.project,
      run = candidate.run,
      baseline = candidate.baseline,
      tick = candidate.tick,
      watches = candidate.watches,
      inspect = candidate.inspect,
      breakpoints = breakpoints(client, candidate.conditions),
      advance = advance,
    })
    if buf and not api.nvim_buf_is_valid(buf) then
      return
    end
    candidate.tick = result.tick
    local lines, positions = trace.render(candidate, result, failure)
    revisions = source_revisions(client, result.events)
    state, view, targets = candidate, result, positions
    if not buf then
      local old = sessions[client.id]
      buf = ui.scratch("M1 Trace")
      sessions[client.id] = buf
      if old and api.nvim_buf_is_valid(old) then
        api.nvim_buf_delete(old, { force = true })
      end
      vim.cmd("botright split")
      api.nvim_set_current_buf(buf)
      vim.wo.wrap = false
    end
    ui.render(buf, lines)
  end
  load(state)
  local function action(key)
    local next_state = vim.deepcopy(state)
    next_state.inspect = nil
    local row = targets[api.nvim_win_get_cursor(0)[1]] or {}
    local advance
    if key == "n" then
      next_state.tick = math.min(view.ticks - 1, view.tick + 1)
    elseif key == "p" then
      next_state.tick = math.max(0, view.tick - 1)
    elseif key == "t" then
      local text =
        ui.input("Tick (0–" .. (view.ticks - 1) .. ")", tostring(view.tick))
      if not text then
        return
      end
      if not text:match("^%d+$") or tonumber(text) >= view.ticks then
        error("Choose a tick in this run.", 0)
      end
      next_state.tick = tonumber(text)
    elseif key == "F" then
      if not failure then
        return
      end
      next_state.tick = failure.tick
    elseif key == "c" then
      advance = "next"
    elseif key == "C" then
      advance = "previous"
    elseif key == "b" then
      local condition = ui.input("Stop when a channel comparison is true")
      if not condition or condition == "" then
        return
      end
      table.insert(next_state.conditions, condition)
      advance = "next"
    elseif key == "B" then
      next_state.conditions = {}
    elseif key == "w" then
      local name = ui.select(view.channels, "Add or remove a watch")
      if not name then
        return
      end
      local index = vim.fn.index(next_state.watches, name)
      if index >= 0 then
        table.remove(next_state.watches, index + 1)
      else
        table.insert(next_state.watches, name)
      end
    elseif key == "d" then
      local input = ui.file("Compare with a scenario or log", vim.fn.getcwd())
      if not input then
        return
      end
      next_state.baseline = {
        input = vim.uri_from_fname(input),
        config = state.run.config,
        skipProjectConfig = state.run.skipProjectConfig,
      }
    elseif key == "D" then
      next_state.baseline = nil
    elseif key == "i" then
      if not view.execution then
        error("Overrides require m1-eval with --debug-trace.", 0)
      end
      local names = vim.deepcopy(view.inputs)
      for _, name in ipairs(view.channels) do
        if not vim.tbl_contains(names, name) then
          table.insert(names, name)
        end
      end
      local name = ui.select(names, "Override an input")
      if not name then
        return
      end
      local text = ui.input("Temporary JSON value or series for " .. name)
      if not text or text == "" then
        return
      end
      local ok, value = pcall(vim.json.decode, text)
      if not ok then
        error("Use JSON for the override value.", 0)
      end
      next_state.baseline = next_state.baseline or vim.deepcopy(state.run)
      next_state.run.overrides = next_state.run.overrides or {}
      next_state.run.overrides[name] = value
      if not vim.tbl_contains(next_state.watches, name) then
        table.insert(next_state.watches, name)
      end
    elseif key == "r" then
      next_state.run.overrides = nil
    elseif key == "R" then
      request(client, { project = state.project, close = true })
    elseif key == "<CR>" then
      if row.difference then
        next_state.tick = row.difference.tick
        if not vim.tbl_contains(next_state.watches, row.difference.name) then
          table.insert(next_state.watches, row.difference.name)
        end
      elseif row.event then
        next_state.tick = row.event.tick
        next_state.inspect = row.event.id
      else
        return
      end
    elseif key == "s" then
      local loc = row.event and row.event.location
      if type(loc) ~= "table" then
        return
      end
      local filename = source_file(client, loc.uri)
      if not filename then
        return
      end
      local source = vim.fn.bufnr(filename)
      if source >= 0 and vim.bo[source].modified then
        error("Save the script and reload the trace first.", 0)
      end
      local saved = revisions[loc.uri]
      if not saved or not vim.deep_equal(saved, revision(filename)) then
        error("The saved script changed or is missing. Press R to reload the trace.", 0)
      end
      if api.nvim_win_is_valid(source_win) then
        api.nvim_set_current_win(source_win)
      else
        vim.cmd("vsplit")
      end
      vim.lsp.util.show_document(
        loc,
        client.offset_encoding,
        { reuse_win = true, focus = true }
      )
      return
    end
    load(next_state, advance)
  end

  local busy = false
  for _, key in ipairs({
    "n",
    "p",
    "t",
    "F",
    "c",
    "C",
    "b",
    "B",
    "w",
    "d",
    "D",
    "i",
    "r",
    "R",
    "<CR>",
    "s",
    "a",
  }) do
    vim.keymap.set("n", key, function()
      if busy then
        return
      end
      busy = true
      ui.run(function()
        local ok, err = pcall(action, key)
        busy = false
        if not ok then
          error(err, 0)
        end
      end)
    end, { buffer = buf, silent = true })
  end
  api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      if sessions[client.id] == buf then
        sessions[client.id] = nil
        if vim.lsp.get_client_by_id(client.id) then
          ui.run(function()
            request(client, { project = state.project, close = true })
          end)
        end
      end
    end,
  })
end

function M.open(name, from_ci)
  ui.run(function()
    local cwd = vim.fn.getcwd()
    local prj = project.project_file()
    local input =
      selected_path(name, cwd, from_ci and "m1-failure.json" or "Scenario or log")
    if not input then
      return
    end
    local failure
    if from_ci then
      failure = trace.failure(input, cwd)
      prj, input = failure.project, failure.scenario
    end
    local client = owner(prj)
    local root = client.root_dir or client.config.root_dir
    local watches = failure and failure.channel and { failure.channel } or {}
    start(client, {
      project = vim.uri_from_fname(project.project_in(root) or prj),
      run = {
        input = vim.uri_from_fname(input),
        config = failure and failure.config and vim.uri_from_fname(failure.config),
        skipProjectConfig = failure and not failure.config or nil,
      },
      tick = failure and failure.tick or 0,
      watches = watches,
      conditions = {},
    }, failure)
  end)
end

return M
