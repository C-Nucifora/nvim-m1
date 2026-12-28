--- Review saved files with m1-project diff. No Git checkout or project edit.
local ui = require("nvim-m1.interactive")
local project = require("nvim-m1.project")
local uv = vim.uv or vim.loop
local M = {}

local choices = {
  "Project files",
  "Calibration files for this project",
  "Project and calibration files",
  "Project against a Git revision",
  "Project and calibration against a Git revision",
}

local function choose(cfg)
  local cwd = vim.fn.getcwd()
  local current = project.project_file(cfg) or ui.file("Current Project.m1prj", cwd)
  if not current then
    return
  end
  local mode = ui.select(choices, "Compare saved files for " .. current)
  if not mode then
    return
  end
  local target = { project = current }
  if mode ~= choices[1] and mode ~= choices[4] then
    target.calibration = ui.file("Current calibration (.m1cfg)", cwd)
    if not target.calibration then
      return
    end
  end
  if mode == choices[4] or mode == choices[5] then
    target.revision = ui.input("Local Git revision", "HEAD")
    if not target.revision or vim.trim(target.revision) == "" then
      return
    end
  else
    target.base = mode == choices[2] and current
      or ui.file("Previous Project.m1prj", cwd)
    if not target.base then
      return
    end
    if target.calibration then
      target.base_calibration = ui.file("Previous calibration (.m1cfg)", cwd)
      if not target.base_calibration then
        return
      end
    end
  end
  return target
end

local function git_files(target, dir)
  local function git(...)
    return ui.command({ "git", ... }, vim.fs.dirname(target.project))
  end
  local root =
    assert(uv.fs_realpath((git("rev-parse", "--show-toplevel"):gsub("\r?\n$", ""))))
  local prefix = vim.fs.normalize(root, { expand_env = false }):gsub("/$", "") .. "/"
  local id = vim.trim(
    git("rev-parse", "--verify", "--end-of-options", target.revision .. "^{commit}")
  )
  if not id:match("^%x+$") or (#id ~= 40 and #id ~= 64) then
    error("Invalid Git revision.", 0)
  end
  local function read(filename, name)
    local file =
      vim.fs.normalize(assert(uv.fs_realpath(filename)), { expand_env = false })
    if file:sub(1, #prefix) ~= prefix then
      error("Choose files in the same repository as the current project.", 0)
    end
    local blob = git("cat-file", "blob", id .. ":" .. file:sub(#prefix + 1))
    local output = dir .. "/" .. name
    local f = assert(io.open(output, "wb"))
    local ok, err = f:write(blob)
    assert(f:close())
    assert(ok, err)
    return output
  end
  return read(target.project, "Project.m1prj"),
    target.calibration and read(target.calibration, "parameters.m1cfg")
end

function M.compare(bin, target)
  local cwd = vim.fs.dirname(target.project)
  local supported, help = pcall(ui.command, { bin, "diff", "--help" }, cwd)
  if
    not supported
    or not help:find("--base-calibration", 1, true)
    or not help:find("--json", 1, true)
  then
    error("Set project_path to an m1-project binary that supports diff --json.", 0)
  end
  local dir
  local ok, result = pcall(function()
    local previous, calibration = target.base, target.base_calibration
    if target.revision then
      local private = vim.fn.tempname()
      assert(uv.fs_mkdir(private, 448)) -- 0700
      dir = private
      previous, calibration = git_files(target, dir)
    end
    local argv =
      { bin, "diff", "--project", target.project, "--base", previous, "--json" }
    if target.calibration and calibration then
      vim.list_extend(
        argv,
        { "--base-calibration", calibration, "--calibration", target.calibration }
      )
    elseif target.calibration or calibration then
      error("Choose a calibration for both versions.", 0)
    end
    local decoded, data = pcall(vim.json.decode, ui.command(argv, cwd, true))
    if not decoded or not vim.islist(data) then
      error("Unexpected m1-project diff output.", 0)
    end
    return data
  end)
  if dir then
    vim.fn.delete(dir, "rf")
  end
  if not ok then
    error(result, 0)
  end
  return result
end

local function present(value)
  if value == nil or value == vim.NIL then
    return "∅"
  end
  return vim.json.encode(value)
end

local function group(row)
  local field = row.field:lower()
  if row.site and row.site ~= vim.NIL then
    return "Table cells"
  end
  if field:find("security") or field:find("permission") or field:find("access") then
    return "Permissions"
  end
  if field:find("trigger") or field:find("callrate") or field:find("schedule") then
    return "Schedules"
  end
  if row.section == "calibration" then
    return "Calibration"
  end
  return row.section == "project" and "Project" or "Components"
end

function M.lines(rows, target)
  local groups = {}
  for _, row in ipairs(rows) do
    local name = group(row)
    local site = name == "Table cells" and (" [" .. table.concat(row.site, ", ") .. "]")
      or ""
    groups[name] = groups[name] or {}
    local line = string.format(
      "  %s%s · %s · %s  %s → %s",
      row.path,
      site,
      row.field,
      row.change,
      present(row.before),
      present(row.after)
    )
    table.insert(groups[name], (line:gsub("[\r\n]", " ")))
  end
  local lines = {
    string.format("M1 comparison · %d changes · / search · q close", #rows),
    "Previous  " .. (target.revision or target.base),
    "Current   " .. target.project,
  }
  if target.calibration then
    table.insert(
      lines,
      "Calibration  "
        .. (target.base_calibration or target.revision)
        .. " → "
        .. target.calibration
    )
  end
  local names = vim.tbl_keys(groups)
  table.sort(names)
  for _, name in ipairs(names) do
    table.insert(lines, "")
    table.insert(lines, name .. " (" .. #groups[name] .. ")")
    vim.list_extend(lines, groups[name])
  end
  return lines
end

function M.open(cfg)
  ui.run(function()
    local bin = project.resolve_cmd(cfg)
    if not bin then
      error("Set project_path to an m1-project binary with diff support.", 0)
    end
    local target = choose(cfg)
    if not target then
      return
    end
    local rows = M.compare(bin, target)
    if #rows == 0 then
      vim.notify("nvim-m1: no project or calibration changes")
      return
    end
    local lines = M.lines(rows, target)
    local buf = ui.scratch("M1 Comparison")
    ui.render(buf, lines)
    vim.cmd("split")
    vim.api.nvim_set_current_buf(buf)
    vim.wo.wrap = false
  end)
end

return M
