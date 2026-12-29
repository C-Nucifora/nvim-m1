--- Failure artifact validation and rendering for the simulation debugger.
local M = {}
local uv = vim.uv or vim.loop

local function integer(n)
  return type(n) == "number" and n >= 0 and n == math.floor(n)
end

function M.failure(filename, workspace)
  local ok, data = pcall(function()
    local text = table.concat(vim.fn.readfile(filename, "b"), "\n")
    return vim.json.decode(text, { luanil = { object = true } })
  end)
  if not ok then
    error("Choose a readable m1-failure.json with valid JSON.", 0)
  end
  if
    type(data) ~= "table"
    or data.version ~= 1
    or type(data.case) ~= "string"
    or vim.trim(data.case) == ""
    or not integer(data.tick)
    or (data.case_index ~= nil and (not integer(data.case_index) or data.case_index < 1))
    or (data.channel ~= nil and type(data.channel) ~= "string")
  then
    error("Choose a version 1 m1-failure.json with a case and a nonnegative tick.", 0)
  end
  local root = vim.fs
    .normalize(assert(uv.fs_realpath(workspace)), { expand_env = false })
    :gsub("/$", "") .. "/"
  local function resolve(relative, suffix)
    if type(relative) ~= "string" or relative:find(":", 1, true) then
      error("Failure paths must be relative to the checkout.", 0)
    end
    relative = relative:gsub("\\", "/")
    for part in (relative .. "/"):gmatch("(.-)/") do
      if part == "" or part == ".." then
        error("Failure paths must stay inside the checkout.", 0)
      end
    end
    local resolved = uv.fs_realpath(root .. relative)
    if not resolved then
      error("A file referenced by the failure is missing from the checkout.", 0)
    end
    resolved = vim.fs.normalize(resolved, { expand_env = false })
    if
      resolved:sub(1, #root) ~= root
      or vim.fn.filereadable(resolved) ~= 1
      or not vim.tbl_contains(suffix, resolved:lower():match("%.([^./]+)$"))
    then
      error("Use a supported failure file inside the selected checkout.", 0)
    end
    return resolved
  end
  data.project = resolve(data.project, { "m1prj" })
  if vim.fs.basename(data.project):lower() ~= "project.m1prj" then
    error("Choose a Project.m1prj file.", 0)
  end
  data.scenario = resolve(data.scenario, { "toml", "json", "csv" })
  if data.config ~= nil then
    data.config = resolve(data.config, { "m1cfg" })
  end
  return data
end

local function display(v)
  if v == nil or v == vim.NIL then
    return "—"
  end
  return vim.json.encode(v)
end

local function number(value)
  if value == true then
    return 1
  end
  if value == false then
    return 0
  end
  if type(value) == "number" then
    return value
  end
end

local bars = { "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" }
local function plot(current, baseline)
  local min, max = math.huge, -math.huge
  for _, samples in ipairs({ current, baseline }) do
    for _, value in ipairs(samples) do
      local n = number(value)
      if n then
        min, max = math.min(min, n), math.max(max, n)
      end
    end
  end
  local function render(samples)
    local line = {}
    for i, value in ipairs(samples) do
      local n = number(value)
      local index = n
        and (max == min and 4 or (1 + math.floor(7 * (n - min) / (max - min) + 0.5)))
      line[i] = bars[index] or "·"
    end
    return table.concat(line)
  end
  return render(current), render(baseline)
end

local function list(value)
  return type(value) == "table" and value or {}
end

function M.render(state, view, failure)
  local lines, targets = {}, {}
  local function add(text, target)
    table.insert(lines, (text:gsub("[\r\n]", " ")))
    targets[#lines] = target
  end
  add(
    string.format(
      "M1 replay · tick %d of %d · %.9g s · %s",
      view.tick,
      view.ticks - 1,
      view.time,
      vim.fs.basename(vim.uri_to_fname(state.run.input))
    )
  )
  add(
    "n/p step · t tick · c/C next/previous stop · b condition · B clear · w watch"
  )
  add("d compare · D end comparison · i inject · r restore · R reload · q close")
  add("Enter inspect or jump · s source · a all calculations · / search")
  if failure then
    add(
      string.format(
        "CI case %s · %s · F return to tick %d",
        failure.case_index or "",
        failure.case,
        failure.tick
      )
    )
    add(
      string.format(
        "%s · expected %s · recorded %s",
        failure.channel or "",
        display(failure.expected),
        display(failure.actual)
      )
    )
    if type(failure.details) == "string" then
      add(failure.details)
    end
  end
  if not view.execution then
    add(
      "Channel playback only. Install m1-eval with --debug-trace for source and input controls."
    )
  end
  if type(view.notice) == "string" then
    add(view.notice)
  end
  if state.run.overrides then
    add("Temporary inputs  " .. display(state.run.overrides))
  end
  for _, condition in ipairs(state.conditions) do
    add("Break when " .. condition)
  end
  add("")
  add("Watches  (· = missing sample)")
  if #view.watches == 0 then
    add("Press w to choose a channel.")
  end
  for _, watch in ipairs(view.watches) do
    local current, previous = list(watch.samples), list(watch.baseline)
    local a, b = plot(current, previous)
    add(
      string.format(
        "  %s  %s  %s  %s",
        watch.name,
        display(current[view.tick + 1]),
        a,
        type(watch.origin) == "string" and watch.origin or ""
      )
    )
    if state.baseline then
      add("  baseline  " .. display(previous[view.tick + 1]) .. "  " .. b)
    end
  end
  if state.baseline then
    add("")
    add("First differences · baseline → current")
    if #view.differences == 0 then
      add("The channel values match.")
    end
    for _, row in ipairs(view.differences) do
      add(
        string.format(
          "  Tick %d  %s  %s → %s",
          row.tick,
          row.name,
          display(row.before),
          display(row.after)
        ),
        { difference = row }
      )
    end
  end
  if view.execution then
    add("")
    add(state.inspect and "Inputs to #" .. state.inspect or "Calculations")
    for _, e in ipairs(view.events) do
      local location = type(e.location) == "table"
          and (e.script .. ":" .. (e.location.range.start.line + 1))
        or e.script
      local expression = type(e.expression) == "string" and e.expression or e.name
      add(
        string.format(
          "  #%d  tick %d %s · %s %s = %s · %s · %s%s",
          e.id,
          e.tick,
          e.phase,
          e.kind,
          e.name,
          display(e.value),
          expression,
          location,
          #e.inputs > 0 and ("  ← #" .. table.concat(e.inputs, ", #")) or ""
        ),
        { event = e }
      )
    end
  end
  return lines, targets
end

return M
