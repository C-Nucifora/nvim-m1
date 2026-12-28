# nvim-m1

Neovim plugin for [M1 script](https://github.com/C-Nucifora/m1-tools)
(`.m1scr`). LSP, tree-sitter highlighting, format-on-save, standalone
linting, and project-file editing in a single `setup()` call — the Neovim
equivalent of [m1-vscode](https://github.com/nedlane/m1-vscode).

**The M1 toolchain is bundled**: the install hook downloads the pinned,
prebuilt `m1-lsp` / `m1-fmt` / `m1-lint` / `m1-project` binaries for your
platform — there is nothing to install by hand, and `:checkhealth nvim-m1`
verifies the result.

## Requirements

- Neovim ≥ 0.10 (on 0.10,
  [nvim-lspconfig](https://github.com/neovim/nvim-lspconfig) is required;
  0.11+ uses the native LSP API)
- A C compiler on `$PATH` — the `m1` parser is compiled from
  [tree-sitter-m1](https://github.com/C-Nucifora/tree-sitter-m1)'s sources on
  first setup
- `curl` on `$PATH` — used to download the bundled toolchain (on macOS, also
  `codesign` from the Xcode CLT: binaries are re-signed ad-hoc so Apple
  Silicon's code-signing check doesn't kill them)
- Optional: [conform.nvim](https://github.com/stevearc/conform.nvim) for
  format-on-save, [nvim-lint](https://github.com/mfussenegger/nvim-lint) for
  standalone lint — both have built-in fallbacks when absent

## Installation

```lua
-- lazy.nvim
{
  "C-Nucifora/nvim-m1",
  dependencies = {
    "C-Nucifora/tree-sitter-m1", -- the m1 grammar + queries (required)
    { "nvim-treesitter/nvim-treesitter", optional = true },
    { "neovim/nvim-lspconfig", optional = true }, -- only needed on Neovim 0.10
    { "stevearc/conform.nvim", optional = true },
    { "mfussenegger/nvim-lint", optional = true },
  },
  -- Downloads the bundled M1 toolchain for your platform on install/update.
  -- Same as running :M1Install.
  build = function()
    require("nvim-m1.install").install()
  end,
  ft = { "m1scr", "m1prj" },
  opts = {},
}
```

Binaries you provide yourself still win: anything on `$PATH` (or pointed to
via `server_path` / `project_path`) is used over the bundled toolchain.
Highlighting works through Neovim core — the plugin compiles and registers
the parser itself, so it does not depend on a particular nvim-treesitter
branch.

The compiled parser tracks a fingerprint of its C sources and headers. After
updating `tree-sitter-m1`, the next setup rebuilds stale parsers automatically,
including existing installs without a fingerprint. Restart Neovim after updating
an already loaded grammar; Neovim retains loaded languages for the session.

### Options

| Key | Default | Description |
| --- | --- | --- |
| `server_path` | `nil` | Path to the m1-lsp binary; `nil` searches `$PATH`. |
| `project_path` | `nil` | Path to the m1-project binary (powers `:M1CreateChannel` etc.); `nil` searches `$PATH`. |
| `format_on_save` | `true` | Format `.m1scr` on write with m1-fmt. |
| `lint_on_save` | `true` | Lint `.m1scr` on write with m1-lint. |
| `filetypes` | `{ "m1scr" }` | Script filetypes to wire. |
| `attach_m1prj` | `true` | Also attach m1-lsp to `Project.m1prj` (rename a channel from its declaration). |
| `root_markers` | `{ "Project.m1prj", ".git" }` | Files marking a project root. |
| `auto_install_parser` | `true` | Build the `m1` parser when missing or grammar sources change. |
| `lint_on_insert_leave` | `false` | Also lint on `InsertLeave`. |
| `codelens` | `true` | Show m1-lsp code lenses (e.g. a script's `⚡ N Hz` rate); run the lens under the cursor with `:M1CodeLensRun`. |
| `capabilities` / `on_attach` | — | Forwarded to the LSP client. |
| `settings` | `{}` | Unified m1-lsp config (lint/format/diagnostics), e.g. `{ lint = { max_line_length = 100 } }`. A workspace `m1-tools.toml` overrides it. |

For **project-level** config shared with teammates (and the VS Code
extension), commit an `m1-tools.toml` to the project root — the server
discovers it and it overrides `settings` (see the
[m1-tools configuration docs](https://github.com/C-Nucifora/m1-tools#configuration)).
Generate one via `:M1GenerateConfig`.

To opt into aligning comparisons and logical operators in wrapped conditions,
use `settings = { format = { align_conditions = true } }` in the plugin setup,
or set `align_conditions = true` under `[format]` in `m1-tools.toml`. The
default is `false`; the same setting reaches the server at initialization.

Installs use a lock in `stdpath("data")/nvim-m1/bin/.install-lock`, shared
by all Neovim sessions using that data directory. Wait for the active install
before retrying a rejected request. The lock is removed on completion and
normal editor exit. A forced termination can leave it behind. Check the PID
in its `owner` file and confirm no installation is running before removing
that directory and retrying. Downloads and manifest updates use separate
unique temporary files; an abandoned download is never reused.

### Bundled toolchain update proposals

A daily workflow checks all four bundled tools for newer stable GitHub
releases. It proposes a pin update and one patch bump of `VERSION` only after
all three supported platform binaries and their `SHA256SUMS` entries exist.
Native GitHub asset digests are checked against the manifest when available.
Incomplete releases fail validation without changing the pins. Repeated runs
leave an identical open proposal branch untouched so approvals are preserved.

The workflow needs a repository secret named `GH_PAT` with permission to push
branches and create pull requests. Its pushes must trigger the normal PR CI;
the workflow reports a setup error if the secret is absent. It neither
auto-merges proposals nor publishes to an editor marketplace. Review, approval
and merge trigger the existing `VERSION` release workflow; plugin-manager
updates then pick up the released plugin and its bundled tool pins.

### Commands

| Command | Action |
| --- | --- |
| `:M1Format` / `:M1FormatToggle` | Format the buffer now / toggle format-on-save. |
| `:M1Lint` | Lint the current buffer now. |
| `:M1GenerateConfig` | Write a default `m1-tools.toml` to the project root. |
| `:M1CreateChannel` / `:M1CreateParameter` / `:M1CreateGroup` / `:M1CreateFunction` / `:M1CreateScheduledFunction` / `:M1CreateConstant` / `:M1CreateTable` | Create components in `Project.m1prj` (prompting for the details). |
| `:M1SetSecurity` / `:M1SetType` / `:M1SetUnit` / `:M1SetCallRate` / `:M1SetQuantity` / `:M1SetFormat` / `:M1SetDps` / `:M1SetDisplayRange` / `:M1SetValidation` | Set a component's properties (pickers driven by the project model). |
| `:M1AddTag` / `:M1RemoveTag` | Add or remove a System/Type tag. |
| `:M1RenameComponent` / `:M1DeleteComponent` | Rename (updating trigger references) or delete a component. |
| `:M1CompareProject` | Review project and calibration changes against saved files or Git. |
| `:M1ValidateProject` | Validate `Project.m1prj` structure into the quickfix list. |
| `:M1SecurityMatrix` | Show the secured components × access-level audit matrix (read-only scratch buffer). |
| `:M1Install` / `:M1Update` | Download the bundled toolchain at the pinned versions. |
| `:M1RestartServer` | Restart the `m1-lsp` server (use after `:M1Update` to cycle a stale process). |
| `:M1DebugSimulation [file]` | Replay a saved scenario or log in a read-only split. |
| `:M1OpenFailure [file]` | Jump to the recorded tick in an M1 CI failure artifact. |
| `:M1Breakpoint [condition]` | Toggle a simulation breakpoint on this script line. |
| `:M1Simulation [file]` | Select a scenario or log for the current project. Omit the file to open a prompt. |
| `:M1Tick [tick]` | Inspect a zero-based tick, `first` or `last`. |
| `:M1TickNext` / `:M1TickPrevious` | Move one sample forward or back. |
| `:M1SimulationStop` | Return to ordinary hover and inlay hints. |
| `:checkhealth nvim-m1` | Verify Neovim version, toolchain binaries, parser and integrations. |

Project commands retain the project selected when the command starts, including
while prompts are open. Plugin integrations can use
`require("nvim-m1.project").bind_project(cfg, absolute_project_file)` to obtain a
config bound to a specific project without changing the shared config. Pass that
config to project queries and editors; `project_file(cfg)` returns its target.

The project-editing commands drive `Project.m1prj` through the
[m1-project](https://github.com/nedlane/m1-project) binary (the same tool the
VS Code extension uses) — the language server stays read-only and reloads
automatically after an edit.

### Compare projects and calibrations

Run `:M1CompareProject` in a saved project script. Pick previous files or
a local Git revision such as `HEAD`. For calibration-only reviews, pick two
`.m1cfg` files for the same project. Git comparisons read the same paths at
the chosen commit without changing the working tree or index.

Search the read-only split with `/` and close it with `q`. It groups permissions,
schedules, calibration values and table cells. Coordinates are zero-based X, Y,
Z. The symbol `∅` marks a missing field and `""` an empty value. The comparison
covers fields supported by `m1-project diff` and excludes script bodies.
Set `project_path` to a compatible binary if the installed tool lacks this command.

### Inspect a simulation

Open a saved script, then run `:M1Simulation checks/idle.toml`. Relative
paths start in Neovim's working directory. Hover over a channel with `K`
to see its value at the first sample. For inline values, enable Neovim's
inlay hints with `:lua vim.lsp.inlay_hint.enable(true, { bufnr = 0 })`.

If a regression fails at tick 12, run `:M1Tick 12` and `:M1TickPrevious`
to inspect the preceding sample. Numeric navigation requires a server
that advertises `experimental.m1EvalTick`. With an older server use
`:M1Tick first` and `:M1Tick last`. Those select each channel's first or
last recorded sample. A channel first written later in the run can have a
first sample but no value at tick 0. Select a number before stepping
away from a named sample. To use a newer build, set
`server_path` in `setup()`. The statusline shows the requested tick.
Check the server warning if the tick falls outside the run.

The command accepts TOML and JSON scenarios or CSV logs. Set
`settings = { eval = { inlay_values = false } }` for hover only.
The selection lasts for this
server session and applies only to buffers attached to that project.
Use the same saved scripts and calibration as the test being inspected.

### Debug a recorded simulation

Save the project scripts and run `:M1DebugSimulation scenario.toml`. JSON
scenarios and CSV logs work too. Playback runs locally and never connects
to an ECU. The debugger has its own cursor, independent of hover settings.

| Key | Action |
| --- | --- |
| `n`, `p`, `t` | Step forward, back or enter a zero-based tick. |
| `w` | Add or remove a watch. The plot preserves missing samples as `·`. |
| `b`, `B` | Add a channel condition or clear channel conditions. |
| `c`, `C` | Continue to the next or previous matching breakpoint. |
| Enter, `s`, `a` | Inspect a calculation's inputs, open its source, or show all calculations. |
| `d`, `D` | Compare another run with identical tick times, or end comparison. Press Enter on a difference to jump to it. |
| `i`, `r` | Inject a temporary input and compare against the original run, or restore inputs. |
| `F`, `R`, `q` | Return to the CI failure, reload saved inputs, or close the debugger. |

Use `:M1Breakpoint` in a script to toggle a source stop. You can add a
condition such as `:M1Breakpoint Root.Fan.Temperature >= 95`. Temporary
inputs accept JSON numbers, booleans and, for scenarios, time series such
as `{"series":[[0,20],[0.1,100]]}`. They leave files untouched.

For CI failures, open a script in the affected project and set Neovim's
working directory to the checkout root. Run `:M1OpenFailure m1-failure.json`
with the recorded scenario and calibration at their original relative paths.
If CI omitted a calibration, replay and comparisons also omit it, even when
the project contains `parameters.m1cfg`.
Keep artifacts and LSP logs private.

Set `server_path` to an m1-lsp build with `m1TraceDebugger`. For source
breakpoints, calculations, calibration files and input overrides, place an
`m1-eval` build supporting `--debug-trace` beside the server or on `PATH`,
or set `M1_EVAL_PATH` before launching Neovim. Restart the server after
changing binaries. Channel playback, conditions and comparisons still work
with the embedded evaluator.

### Extras

A statusline component
(`require("nvim-m1.statusline").component` — shows `m1 v<server-version>`
when attached) and which-key labels for every `:M1*` command
(`require("nvim-m1.whichkey").register()`).

**Snippets.** The construct *heads* (`if` / `when` / `expand` / `local` /
`static`) already arrive from `m1-lsp` completion as
[`InsertTextFormat::Snippet`](https://github.com/C-Nucifora/m1-lsp), so any
snippet-aware completion expands them — nvim-m1 does not re-ship those. It does
bundle the few idioms the server has no path for, in
[`snippets/m1scr.json`](snippets/m1scr.json) (VS Code snippet format):

| Prefix | Expands to |
| --- | --- |
| `is` | a standalone `is (…) { … }` arm of a `when` block |
| `ifelse` | the full Allman `if … else …` skeleton (the LSP emits only the no-`else` `if`) |
| `nanguard` | the ECU-legal `Target = Calculate.IsNAN(v) ? fallback : v;` guard the invalid-value tracer recognises |
| `m1finite` | the `// @m1:requires-finite` annotation |
| `m1allow` | the `// @m1:allow(Txxx)` diagnostic suppression |

Loading is opt-in (like conform.nvim / nvim-lint). With
[LuaSnip](https://github.com/L3MON4D3/LuaSnip), point its `from_vscode` loader
at the bundled file:

```lua
require("luasnip.loaders.from_vscode").load({
  paths = { require("nvim-m1.snippets").dir() },
})
```

Engine-free, you can expand one by prefix or name through Neovim's native
`vim.snippet` (0.10+) — e.g. bind it to a key:

```lua
vim.keymap.set("i", "<C-g>n", function()
  require("nvim-m1.snippets").expand("nanguard")
end, { desc = "M1: insert NaN guard" })
```

## Development

```sh
scripts/test.sh   # headless plenary-busted suite
```

The suite covers config resolution, the m1-lint JSON parser, setup wiring,
and an end-to-end lint run against the real `m1-lint` binary when it is on
`$PATH`. Test fixtures are synthetic — no project data is checked in. Lua is
formatted with `stylua` (a separate CI job).

## License

GPL-3.0-or-later — see [LICENSE](LICENSE).

## Trademark

Independent, community-built open-source tooling for the MoTeC® M1 script
language. Not affiliated with, authorised, or endorsed by MoTeC Pty Ltd.
"MoTeC" and "M1" are trademarks of MoTeC Pty Ltd.
