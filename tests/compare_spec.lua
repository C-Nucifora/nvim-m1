local compare = require("nvim-m1.compare")
local ui = require("nvim-m1.interactive")

describe("project comparisons", function()
  local original, dir, project, cfg, id
  before_each(function()
    original = vim.system
    dir = vim.fn.tempname()
    vim.fn.mkdir(dir)
    project, cfg = dir .. "/Current Project.m1prj", dir .. "/Current.m1cfg"
    vim.fn.writefile({ "current" }, project)
    vim.fn.writefile({ "current map" }, cfg)
    id = string.rep("b", 40)
  end)

  after_each(function()
    vim.system = original
    vim.fn.delete(dir, "rf")
  end)

  it("groups cells, triggers and permissions while preserving absent values", function()
    local rows = vim.json.decode([=[
      [
        {"path":"Root.Pump","field":"Props.Security","change":"added","before":null,"after":""},
        {"path":"Root.Pump.Tick","field":"Props.SelectedTrigger","change":"removed","before":"On 1Hz","after":null},
        {"path":"Root.Map","field":"Body.Value","change":"changed","site":[1,0,0],"before":"3.0","after":"3.5"}
      ]
    ]=])
    local text =
      table.concat(compare.lines(rows, { project = project, base = project }), "\n")
    for _, fragment in ipairs({
      "Permissions (1)",
      '∅ → ""',
      "Schedules (1)",
      "Table cells (1)",
      "Root.Map [1, 0, 0]",
      '"3.0" → "3.5"',
    }) do
      assert.is_truthy(text:find(fragment, 1, true), text)
    end
  end)

  for _, status in ipairs({ 1, 2 }) do
    it("reads Git blobs without checkout and cleans up on exit " .. status, function()
      local base, completed, problem, changes
      local target = { project = project, calibration = cfg, revision = "HEAD~1" }
      vim.system = function(args, _, done)
        local function send(text)
          done({ code = 0, stdout = text })
        end
        if args[1] == "git" then
          if args[3] == "--show-toplevel" then
            return send(dir .. "\n")
          end
          if args[3] == "--verify" then
            assert.same(
              { "git", "rev-parse", "--verify", "--end-of-options", "HEAD~1^{commit}" },
              args
            )
            return send(id .. "\n")
          end
          assert.equals("cat-file", args[2])
          assert.equals("blob", args[3])
          assert.is_true(
            args[4] == id .. ":Current Project.m1prj"
              or args[4] == id .. ":Current.m1cfg"
          )
          return send("\176\r\n")
        end
        if args[3] == "--help" then
          return send("--base-calibration --json")
        end
        base = vim.fs.dirname(args[6])
        for _, file in ipairs({ args[6], args[9] }) do
          local handle = assert(io.open(file, "rb"))
          local bytes = handle:read("*a")
          handle:close()
          assert.equals("\176\r\n", bytes)
        end
        done({ code = status, stdout = "[{}]", stderr = "private calibration data" })
      end
      ui.run(function()
        local ok, value = pcall(compare.compare, "m1-project", target)
        if ok then
          changes = value
        else
          problem = value
        end
        completed = true
      end)
      assert.is_true(vim.wait(2000, function()
        return completed
      end))
      if status == 1 then
        assert.equals(1, #(changes or {}), problem)
      else
        assert.equals("m1-project could not compare the selected files.", problem)
      end
      assert.equals(0, vim.fn.isdirectory(base))
      assert.same({ "current" }, vim.fn.readfile(project))
    end)
  end
end)
