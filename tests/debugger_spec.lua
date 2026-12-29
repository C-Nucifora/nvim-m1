local trace = require("nvim-m1.trace")
local debugger = require("nvim-m1.debugger")
local api = vim.api
local uv = vim.uv or vim.loop

describe("trace replay", function()
  local dir, root, receipt, failure, original
  local function write(patch)
    vim.fn.writefile(
      { vim.json.encode(vim.tbl_extend("force", failure, patch or {})) },
      receipt
    )
  end
  before_each(function()
    dir = vim.fn.tempname()
    root = dir .. "/workspace"
    receipt = dir .. "/m1-failure.json"
    vim.fn.mkdir(root, "p")
    failure = {
      version = 1,
      case = "Fan response",
      case_index = 2,
      project = "PROJECT.M1PRJ",
      scenario = "faulted.json",
      tick = 3,
      channel = "Root.Fan.Requested",
      actual = true,
      expected = false,
    }
    for _, name in ipairs({ "PROJECT.M1PRJ", "faulted.json", "Fan Update.m1scr" }) do
      vim.fn.writefile({ "sample" }, root .. "/" .. name)
    end
    write()
    original = {
      cwd = vim.fn.getcwd(),
      win = api.nvim_get_current_win(),
      buffer = api.nvim_get_current_buf(),
      clients = vim.lsp.get_clients,
      by_id = vim.lsp.get_client_by_id,
      notify = vim.notify,
      input = vim.ui.input,
    }
  end)
  after_each(function()
    vim.lsp.get_clients, vim.lsp.get_client_by_id, vim.notify =
      original.clients, original.by_id, original.notify
    vim.cmd.cd(original.cwd)
    vim.ui.input = original.input
    api.nvim_set_current_win(original.win)
    api.nvim_set_current_buf(original.buffer)
    vim.fn.delete(dir, "rf")
  end)
  it("keeps malformed artifact contents out of notifications", function()
    vim.fn.writefile({ "private channel data" }, receipt)
    local ok, message = pcall(trace.failure, receipt, root)
    assert.is_false(ok)
    assert.matches("valid JSON", message)
    assert.is_nil(message:find("private channel data", 1, true))
  end)
  it(
    "resolves relative files against the selected checkout and rejects escapes",
    function()
      local file = trace.failure(receipt, root)
      assert.equals(uv.fs_realpath(root .. "/faulted.json"), file.scenario)
      assert.equals(3, file.tick)
      assert.is_false(file.expected)
      for _, patch in ipairs({
        { version = 0 },
        { tick = -1 },
        { tick = 1.25 },
        { case_index = 0 },
        { project = "/elsewhere/Project.m1prj" },
        { scenario = "../m1-failure.json" },
        { config = "C:\\other\\parameters.m1cfg" },
      }) do
        write(patch)
        assert.has_error(function()
          trace.failure(receipt, root)
        end)
      end
      if uv.fs_symlink(receipt, root .. "/linked.json") then
        write({ scenario = "linked.json" })
        assert.has_error(function()
          trace.failure(receipt, root)
        end)
      end
    end
  )

  it("preserves missing and false samples on a shared comparison scale", function()
    local state = {
      run = { input = vim.uri_from_fname(root .. "/faulted.json") },
      conditions = {},
      baseline = {},
    }
    local rows, targets = trace.render(state, {
      tick = 1,
      ticks = 3,
      time = 0.1,
      execution = true,
      watches = {
        {
          name = failure.channel,
          samples = { vim.NIL, false, true },
          baseline = {
            true,
            true,
            false,
          },
        },
      },
      differences = {
        { tick = 1, name = failure.channel, before = true, after = false },
      },
      events = {},
    }, failure)
    local text = table.concat(rows, "\n")
    assert.is_truthy(text:find("false  ·▁█", 1, true))
    assert.is_truthy(text:find("baseline  true  ██▁", 1, true))
    assert.is_truthy(text:find("expected false · recorded true", 1, true))
    for _, target in pairs(targets) do
      if target.difference then
        assert.equals(1, target.difference.tick)
        return
      end
    end
    error("missing difference target")
  end)

  local function open_trace(script, events)
    local requests, errors = {}, {}
    local client = {
      id = 42,
      root_dir = root,
      offset_encoding = "utf-16",
      server_capabilities = {
        experimental = { m1TraceDebugger = true },
      },
    }
    client.request = function(...)
      local args = { ... }
      local i = vim.fn.has("nvim-0.11") == 1 and 2 or 1
      assert.equals("m1/debugTrace", args[i])
      local params, finish = args[i + 1], args[i + 2]
      table.insert(requests, params)
      local trace = {
        tick = params.tick or 0,
        time = 0,
        ticks = 8,
        execution = true,
        watches = {},
        events = events or {},
      }
      finish(nil, trace)
      return true, 1
    end
    vim.lsp.get_clients = function()
      return { { root_dir = dir }, client }
    end
    vim.lsp.get_client_by_id = function()
      return client
    end
    vim.notify = function(message)
      table.insert(errors, message)
    end
    debugger.open(receipt, true)
    assert.is_true(vim.wait(2000, function()
      return #errors > 0 or api.nvim_get_current_buf() ~= script
    end))
    assert.same({}, errors)
    return requests, errors
  end

  it("plays a failure on the owning server with a movable source stop", function()
    vim.cmd.cd(root)
    local script = api.nvim_create_buf(true, false)
    api.nvim_buf_set_name(script, root .. "/Fan Update.m1scr")
    api.nvim_buf_set_lines(script, 0, -1, false, { "Fan = 0;", "Fan = 1;" })
    api.nvim_set_current_buf(script)
    api.nvim_win_set_cursor(0, { 2, 0 })
    debugger.breakpoint("Root.Fan.Requested == 1")
    api.nvim_buf_set_lines(script, 0, 0, false, { "// inserted" })
    vim.bo[script].modified = false
    local requests = open_trace(script)
    assert.equals(3, requests[1].tick)
    assert.equals(vim.uri_from_fname(root .. "/PROJECT.M1PRJ"), requests[1].project)
    assert.is_true(requests[1].run.skipProjectConfig)
    assert.same({ failure.channel }, requests[1].watches)
    local stop = {
      line = 2,
      uri = vim.uri_from_bufnr(script),
      condition = "Root.Fan.Requested == 1",
    }
    assert.same({ stop }, requests[1].breakpoints)
    assert.is_false(vim.bo.modifiable)
    vim.ui.input = function(_, done)
      done("faulted.json")
    end
    vim.fn.maparg("d", "n", false, true).callback()
    assert.is_true(vim.wait(2000, function()
      return #requests == 2
    end))
    assert.is_true(requests[2].baseline.skipProjectConfig)
    vim.fn.maparg("q", "n", false, true).callback()
    assert.is_true(vim.wait(2000, function()
      return #requests == 3
    end))
    assert.is_true(requests[3].close)
    api.nvim_buf_delete(script, { force = true })
  end)

  local function calculation(line)
    return {
      id = 0,
      tick = 3,
      phase = "update",
      kind = "write",
      name = failure.channel,
      value = false,
      script = "Fan Update.m1scr",
      inputs = {},
      location = {
        uri = vim.uri_from_fname(root .. "/Fan Update.m1scr"),
        range = {
          start = { line = line, character = 0 },
          ["end"] = { line = line, character = 6 },
        },
      },
    }
  end

  local function follow()
    api.nvim_win_set_cursor(0, { api.nvim_buf_line_count(0), 0 })
    vim.fn.maparg("s", "n", false, true).callback()
  end

  it("rejects an edited and saved source until the trace reloads", function()
    vim.cmd.cd(root)
    local script = vim.fn.bufadd(root .. "/Fan Update.m1scr")
    vim.fn.bufload(script)
    api.nvim_set_current_buf(script)
    local events = { calculation(0) }
    local requests, errors = open_trace(script, events)
    local replay = api.nvim_get_current_buf()
    api.nvim_buf_set_lines(script, 0, 0, false, { "// inserted" })
    follow()
    assert.equals(replay, api.nvim_get_current_buf())
    assert.matches("Save", errors[1])
    api.nvim_buf_call(script, function()
      vim.cmd("silent write")
    end)
    assert.is_false(vim.bo[script].modified)
    follow()
    assert.equals(replay, api.nvim_get_current_buf())
    assert.matches("reload", errors[2])
    events[1] = calculation(1)
    vim.fn.maparg("R", "n", false, true).callback()
    assert.is_true(vim.wait(2000, function()
      return #requests == 3 and vim.fn.getline("$"):find("m1scr:2") ~= nil
    end))
    follow()
    assert.equals(script, api.nvim_get_current_buf())
    assert.equals(2, api.nvim_win_get_cursor(0)[1])
    assert.equals(2, #errors)
    api.nvim_buf_delete(replay, { force = true })
    api.nvim_buf_delete(script, { force = true })
  end)

  it("refuses externally replaced or missing scripts without open buffers", function()
    vim.cmd.cd(root)
    local _, errors = open_trace(api.nvim_get_current_buf(), { calculation(0) })
    local replay = api.nvim_get_current_buf()
    local file = root .. "/Fan Update.m1scr"
    assert(uv.fs_rename(file, file .. ".old"))
    vim.fn.writefile({ "edited" }, file)
    follow()
    assert.equals(replay, api.nvim_get_current_buf())
    assert.matches("reload", errors[1])
    vim.fn.delete(file)
    follow()
    assert.equals(replay, api.nvim_get_current_buf())
    assert.matches("reload", errors[2])
    api.nvim_buf_delete(replay, { force = true })
  end)
end)
