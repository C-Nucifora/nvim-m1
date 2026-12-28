--- Nonblocking prompts and local commands for read-only editor views.
local M = {}

--- Allow a command to await several choices without nesting callbacks.
function M.run(fn)
  local thread = coroutine.create(fn)
  local function resume(...)
    local ok, register = coroutine.resume(thread, ...)
    if not ok then
      vim.notify("nvim-m1: " .. tostring(register), vim.log.levels.ERROR)
    elseif coroutine.status(thread) ~= "dead" then
      local registered, err = pcall(register, vim.schedule_wrap(resume))
      if not registered then
        vim.schedule(function()
          resume(nil, tostring(err))
        end)
      end
    end
  end
  resume()
end

function M.input(prompt, default, completion)
  local answer, err = coroutine.yield(function(done)
    vim.ui.input(
      { prompt = prompt .. ": ", default = default, completion = completion },
      done
    )
  end)
  if err then
    error(err, 0)
  end
  return answer
end

function M.select(choices, prompt)
  local value = coroutine.yield(function(done)
    vim.ui.select(choices, { prompt = prompt }, done)
  end)
  return value
end

function M.file(prompt, cwd)
  local value = M.input(prompt, nil, "file")
  if not value or value == "" then
    return
  end
  value = value:gsub("\\ ", " ")
  if
    not value:match("^/")
    and not value:match("^%a:[/\\]")
    and not value:match("^~[/\\]")
  then
    value = cwd .. "/" .. value
  end
  local filename = vim.fs.normalize(value, { expand_env = false })
  if vim.fn.filereadable(filename) ~= 1 then
    error("Choose a readable file. " .. filename, 0)
  end
  return filename
end

--- vim.system returns bytes by default. Preserve raw Git blobs and avoid a shell.
function M.command(argv, cwd, allow_changes)
  local result = coroutine.yield(function(done)
    vim.system(argv, {
      cwd = cwd,
      env = argv[1] == "git" and { GIT_NO_LAZY_FETCH = "1", GIT_TERMINAL_PROMPT = "0" }
        or nil,
    }, done)
  end)
  if not result or (result.code ~= 0 and not (allow_changes and result.code == 1)) then
    -- Command errors and stderr can contain project names and values.
    local message = argv[1] == "git"
        and "Git could not read the selected revision or files."
      or "m1-project could not compare the selected files."
    error(message, 0)
  end
  return result.stdout or ""
end

function M.scratch(title)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_set_name(buf, title .. " (" .. buf .. ")")
  vim.keymap.set("n", "q", function()
    vim.api.nvim_buf_delete(buf, { force = true })
  end, { buffer = buf, silent = true })
  return buf
end

function M.render(buf, lines)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
end

return M
