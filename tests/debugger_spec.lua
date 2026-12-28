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
    local requests, errors = {}, {}
    local client = {
      id = 42,
      root_dir = root,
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
      finish(
        nil,
        {
          tick = params.tick or 0,
          time = 0,
          ticks = 8,
          execution = true,
          watches = {},
          events = {},
        }
      )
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
    assert.equals(3, requests[1].tick)
    assert.equals(vim.uri_from_fname(root .. "/PROJECT.M1PRJ"), requests[1].project)
    assert.is_true(requests[1].run.skipProjectConfig)
    assert.same({ failure.channel }, requests[1].watches)
    assert.same(
      {
        {
          line = 2,
          uri = vim.uri_from_bufnr(script),
          condition = "Root.Fan.Requested == 1",
        },
      },
      requests[1].breakpoints
    )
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
end)
