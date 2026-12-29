describe("simulation project ownership", function()
  local simulation = require("nvim-m1.simulation")
  local saved, root, buffer, client, attached, prompt, sent, scenario

  before_each(function()
    saved = {
      buffer = vim.api.nvim_get_current_buf(),
      clients = vim.lsp.get_clients,
      by_id = vim.lsp.get_client_by_id,
      input = vim.ui.input,
      notify = vim.notify,
    }
    root = vim.fn.tempname()
    vim.fn.mkdir(root .. "/nested", "p")
    vim.fn.writefile({ "<Project/>" }, root .. "/Project.m1prj")
    scenario = root .. "/input.toml"
    vim.fn.writefile({}, scenario)
    buffer = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(buffer, root .. "/nested/Update.m1scr")
    vim.api.nvim_set_current_buf(buffer)
    sent, prompt = 0, nil
    client = {
      id = 1,
      config = { root_dir = root },
      server_capabilities = { experimental = { m1EvalTick = true } },
      settings = { eval = { enabled = true, tick = 4 } },
      notify = function()
        sent = sent + 1
        return true
      end,
    }
    attached = client
    vim.lsp.get_clients = function(opts)
      local buf = opts.bufnr == 0 and vim.api.nvim_get_current_buf() or opts.bufnr
      return buf == buffer and { attached } or {}
    end
    vim.lsp.get_client_by_id = function(id)
      if id == attached.id then
        return attached
      end
      return id == client.id and client or nil
    end
    vim.ui.input = function(_, cb)
      prompt = cb
    end
    vim.notify = function() end
  end)

  after_each(function()
    vim.lsp.get_clients, vim.lsp.get_client_by_id = saved.clients, saved.by_id
    vim.ui.input, vim.notify = saved.input, saved.notify
    vim.api.nvim_set_current_buf(saved.buffer)
    if vim.api.nvim_buf_is_valid(buffer) then
      vim.api.nvim_buf_delete(buffer, { force = true })
    end
    vim.fn.delete(root, "rf")
  end)

  it("rejects an attached parent for every simulation command", function()
    vim.fn.writefile({ "<Project/>" }, root .. "/nested/Project.m1prj")
    simulation.start(scenario)
    simulation.tick("next")
    simulation.stop()
    assert.equals(0, sent)
    assert.same({ enabled = true, tick = 4 }, client.settings.eval)
  end)

  it("accepts the nested project client with a mixed-case marker", function()
    vim.fn.writefile({ "<Project/>" }, root .. "/nested/PROJECT.M1PRJ")
    client.root_dir = root .. "/nested"
    simulation.start(scenario)
    simulation.tick("next")
    assert.equals(1, client.settings.eval.tick)
    simulation.stop()
    assert.is_false(client.settings.eval.enabled)
    assert.equals(3, sent)
  end)

  it("checks the originating project again after a file prompt", function()
    simulation.start("")
    vim.api.nvim_set_current_buf(saved.buffer)
    vim.fn.writefile({ "<Project/>" }, root .. "/nested/PROJECT.M1PRJ")
    prompt(scenario)
    assert.equals(0, sent)
    assert.is_nil(client.settings.eval.scenario)
  end)

  it("rejects a changed project while selecting a tick", function()
    simulation.tick("")
    vim.fn.writefile({ "<Project/>" }, root .. "/nested/Project.m1prj")
    prompt("10")
    assert.equals(0, sent)
    assert.equals(4, client.settings.eval.tick)
  end)

  it("keeps a valid selection on the originating buffer after switching", function()
    simulation.start("")
    vim.api.nvim_set_current_buf(saved.buffer)
    prompt(scenario)
    assert.equals(1, sent)
    assert.equals(scenario, client.settings.eval.scenario)
  end)

  it("drops a pending selection when the client is replaced", function()
    simulation.start("")
    attached = vim.tbl_extend("force", client, { id = 2 })
    prompt(scenario)
    assert.equals(0, sent)
  end)

  it("drops a pending selection when its buffer is gone", function()
    simulation.tick("")
    vim.api.nvim_buf_delete(buffer, { force = true })
    prompt("last")
    assert.equals(0, sent)
  end)
end)
