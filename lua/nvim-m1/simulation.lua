--- Inspect a scenario or log in the server attached to the current project.
--- Keep the selection in the client session. Workspace files and the plugin's
--- shared settings must stay unchanged when two projects are open.
local M = {}

local function warn(message)
  vim.notify("nvim-m1: " .. message, vim.log.levels.WARN)
end

local function attached(bufnr, expected_id)
  if not vim.api.nvim_buf_is_loaded(bufnr) then
    warn("the original buffer is no longer open")
    return
  end
  local name = require("nvim-m1.lsp").client_name
  local clients = vim.lsp.get_clients({ name = name, bufnr = bufnr })
  local project = require("nvim-m1.project")
  local filename = vim.api.nvim_buf_get_name(bufnr)
  local prj = filename ~= "" and project.find_project(vim.fs.dirname(filename))
  if
    #clients ~= 1
    or (expected_id and clients[1].id ~= expected_id)
    or not project.owns(clients[1], prj)
  then
    warn("open an M1 buffer with one m1-lsp server for its project")
    return
  end
  return clients[1]
end

-- A prompt can outlive the attachment or a change to the project tree.
-- Resolve the original buffer again, even if another buffer now has focus.
local function with_input(value, options, apply)
  if not value then
    return
  end
  local bufnr = vim.api.nvim_get_current_buf()
  local client = attached(bufnr)
  if not client then
    return
  end
  if value ~= "" then
    return apply(client, value)
  end
  local id = client.id
  vim.ui.input(options, function(choice)
    if not choice or choice == "" then
      return
    end
    local current = attached(bufnr, id)
    if current then
      apply(current, choice)
    end
  end)
end

local function numbered(client)
  return vim.tbl_get(client.server_capabilities, "experimental", "m1EvalTick") == true
end

local function send(client, selection)
  if not vim.lsp.get_client_by_id(client.id) then
    warn("the selected server has stopped")
    return
  end
  local settings = vim.deepcopy(client.settings or {})
  settings.eval = selection
  local method = "workspace/didChangeConfiguration"
  local params = { settings = settings }
  local sent
  if vim.fn.has("nvim-0.11") == 1 then
    sent = client:notify(method, params)
  else
    sent = client.notify(method, params)
  end
  if not sent then
    warn("could not update the simulation")
    return
  end
  client.settings = settings
  vim.cmd.redrawstatus()
  local message = selection.enabled and ("requested tick " .. selection.tick)
    or "simulation stopped"
  vim.notify("nvim-m1: " .. message)
end

--- Paths use the editor's working directory, including during an async prompt.
function M.start(path)
  local cwd = vim.fn.getcwd()
  local function select_file(client, name)
    name = vim.fs.normalize(name:gsub("\\ ", " "), { expand_env = false })
    if not name:match("^/") and not name:match("^%a:[/\\]") then
      name = vim.fs.normalize(cwd .. "/" .. name, { expand_env = false })
    end
    if vim.fn.filereadable(name) ~= 1 then
      warn("choose a readable scenario or log file")
      return
    end
    local suffix = name:lower():match("%.([^.]*)$")
    local current = (client.settings or {}).eval
    local selection = {
      enabled = true,
      tick = numbered(client) and 0 or "first",
      inlay_values = type(current) ~= "table" or current.inlay_values ~= false,
    }
    if suffix == "toml" or suffix == "json" then
      selection.scenario = name
    elseif suffix == "csv" then
      selection.log = name
    else
      warn("choose a TOML or JSON scenario, or a CSV log")
      return
    end
    send(client, selection)
  end
  with_input(
    path,
    { prompt = "M1 scenario or log: ", completion = "file" },
    select_file
  )
end

function M.stop()
  local client = attached(vim.api.nvim_get_current_buf())
  if client then
    local previous = (client.settings or {}).eval
    local off = { enabled = false }
    if type(previous) == "table" then
      off.inlay_values = previous.inlay_values
    end
    send(client, off)
  end
end

function M.tick(argument)
  local function select_tick(client, value)
    local selection = vim.deepcopy((client.settings or {}).eval)
    if type(selection) ~= "table" or not selection.enabled then
      warn("start a simulation with :M1Simulation first")
      return
    end
    if value == "first" or value == "last" then
      selection.tick = value
    else
      if not numbered(client) then
        warn("this m1-lsp supports only :M1Tick first and :M1Tick last")
        return
      end
      local tick
      if value == "next" or value == "previous" then
        local current = selection.tick
        if type(current) ~= "number" then
          warn("choose a numbered tick before stepping from first or last")
          return
        end
        tick = current + (value == "next" and 1 or -1)
      elseif value:match("^%d+$") then
        tick = tonumber(value)
      end
      -- LuaJIT numbers cannot distinguish adjacent integers beyond this point.
      if not tick or tick < 0 or tick > 9007199254740991 then
        warn("choose a nonnegative integer tick, first or last")
        return
      end
      selection.tick = tick
    end
    send(client, selection)
  end
  with_input(
    argument,
    { prompt = "M1 tick (zero-based, first or last): " },
    select_tick
  )
end

return M
