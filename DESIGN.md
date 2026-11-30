# gh-review.nvim Design

## Overview

gh-review.nvim is a Neovim 0.10+ plugin for reviewing GitHub pull requests entirely within Neovim. It is the Neovim counterpart to [gh-review.vim](https://github.com/gh-tui-tools/gh-review.vim); the two plugins share a common design, each implemented idiomatically for its editor. gh-review.nvim provides side-by-side diffs, review thread viewing and commenting, commit suggestions, and review submission — all driven by the `gh` CLI and the GitHub GraphQL/REST APIs.

### Scope

The goal of this plugin is to provide the simplest means possible for performing GitHub PR reviews. Anything beyond that is a non-goal — for example, providing any means for dealing with GitHub Issues, Notifications, Discussions, or Actions/Workflows, or even providing any means for other PR-related tasks such as browsing lists of PRs or managing labels, assignees, or requested reviewers. The user is expected to perform those tasks using other tooling.

This plugin is intentionally targeted at the use case where a user has already identified a specific PR or PR branch they are ready to review.

### Shared design

[gh-review.nvim](https://github.com/gh-tui-tools/gh-review.nvim) and [gh-review.vim](https://github.com/gh-tui-tools/gh-review.vim) are parallel implementations of a single design, each using its editor’s native APIs. The UX features — virtual text indicators, floating thread preview, help discovery, better prompts, a statusline component, `@`-mention completion, and a context bar — were designed once and implemented in both plugins simultaneously.

Where they differ is in the APIs they call, not in what the user sees:

| Feature | Neovim | Vim |
|---------|--------|-----|
| Thread indicators | Extmarks with `virt_text` | `prop_add()` virtual text |
| Signs | Extmarks with `sign_text` | `sign_define`/`sign_place` |
| Floating preview | `nvim_open_win(relative=“cursor”)` | `popup_atcursor()` |
| Keymap discovery | `desc` fields (which-key.nvim) | `g?` popup help card |
| Prompts | `vim.ui.select`, `vim.ui.input` | `popup_menu()`, `confirm()` |
| Context bar | `vim.wo.winbar` | Window-local `&statusline` |
| Async | `vim.system()` + `vim.schedule()` | `job_start()` + `timer_start(0, ...)` |
| Omnifunc | Module-local function | Global `def g:GHReviewThreadOmnifunc()` |

#### Configuration parity

Configuration is Neovim-only. gh-review.nvim gained an optional `setup()` in response to [issue #5](https://github.com/gh-tui-tools/gh-review.nvim/issues/5); gh-review.vim has no equivalent. A port needs a `g:gh_review_config` dictionary using identical key names, the same three fold states, and the same single-declaration-drives-apply-and-teardown structure.

Two asymmetries make it more than a transcription. gh-review.vim binds `]f` and `[f` for next/previous file and `g?` on all three surfaces for its help popup, none of which exist on the Neovim side, so it needs its own action names for them. And it currently has no keymap teardown at all, where the Neovim side must remove buffer-local mappings from checked-out real files that survive the diff.

### Dependencies

The plugin uses only what Neovim 0.10 provides out of the box — no nvim-treesitter, no LSP configuration, no picker plugins, no UI frameworks, no async libraries. The sole external dependency is the `gh` CLI. Diff buffers use `syntax=` (not `filetype=`) specifically to avoid triggering FileType autocmds that would attach LSP clients, linters, and treesitter highlighting to ephemeral review buffers. Core `vim.treesitter` is used in exactly one place, to keep the two diff panes highlighted alike; it attaches a highlighter and nothing else, and is part of Neovim rather than a plugin dependency. This is a deliberate choice to keep both the implementation and the user experience as minimal and straightforward as possible — just what’s needed to get the job done.

## Workflows

The plugin is designed around two main workflows that reflect different user roles and intent.

### Checkout workflow

The user is in a clone of the PR’s repo (or has already checked out the PR branch). They run `:GHReview` with no argument, `:GHReview <number>`, or `:GHReview <URL>` where the URL refers to the same repo.

- If the user is already on the PR branch (detected by comparing the current branch name against the PR’s head ref), the plugin skips straight to loading the UI with no checkout prompt.
- If the user is on a different branch but the repo matches, the plugin prompts: “Check out branch feature-x? (Y/n)”. On “Yes”, the branch is fetched via `git fetch origin pull/N/head` and checked out with `git checkout -B`. Push tracking is configured automatically (origin for same-repo PRs; a new remote for fork PRs, matching the SSH/HTTPS protocol of origin).
- If the user declines the checkout, or the checkout fails (e.g., dirty working tree), the plugin falls back to the no-checkout workflow below.
- When checked out, the right/head diff buffer is **editable** — the user can modify files locally and save with `:w`, which writes directly to the working tree. The user can `git push` to push changes back to the PR branch.

### No-checkout workflow

The user may not be in the repo’s clone directory at all, or may be reviewing a PR from a different repo. They run `:GHReview <URL>` where the URL refers to a different repo than the current working directory. This workflow also activates as a fallback when the user declines a checkout or when a checkout fails.

- The plugin detects that the URL’s owner/repo does **not** match the local origin remote (or there is no git repo at all). No checkout is offered or attempted.
- All diff content is fetched via `git show` (falling back to GraphQL blob queries if the ref is not available locally).
- The right/head diff buffer is **read-only** (`buftype=nofile`, `nomodifiable`).
- The user can still add comments, commit suggestions, and manage reviews through the GitHub API.

The checkout workflow is typically used by a project maintainer reviewing a contributor’s PR — they check out the branch so they can make edits, commit fixes, and push directly. The no-checkout workflow is more typical of a non-maintainer reviewer who only needs to read the diff and leave comments.

### What differs between the workflows

| Capability                       | Checkout        | No checkout |
|----------------------------------|-----------------|-------------|
| Right/head buffer                | Editable (`buftype=acwrite`) | Read-only |
| `:w` writes to working tree      | Yes             | No          |
| External change detection        | Yes (mtime tracking) | N/A    |
| Push changes to PR branch        | Yes (`git push`) | No         |
| Jump to file from diff (`gF`)    | Yes             | No          |
| Add review comments              | Yes             | Yes         |
| Commit suggestions (`gs`)        | Yes             | Yes         |
| Resolve/unresolve threads        | Yes             | Yes         |
| Start/submit/discard reviews     | Yes             | Yes         |

The `state.is_local_checkout()` flag controls this distinction. It is set to `true` when the branch is checked out (or was already checked out), and `false` otherwise. `setup_diff_buffer()` checks this flag to decide whether the right buffer is editable or read-only.

## Architecture

### Module structure

```
plugin/gh_review.lua          Entry point: commands, highlights, fold guard
lua/gh_review/
  init.lua                    Top-level orchestration (open, close, review lifecycle)
  config.lua                  User configuration: defaults, validation, keymap and fold helpers
  api.lua                     Async wrapper around the gh CLI
  graphql.lua                 GraphQL query/mutation constants
  state.lua                   Centralized state management
  review.lua                  Review API for file explorer adapters
  explorer.lua                Owns the file explorer adapter and routes changed-files calls to it
  watch.lua                   Local working-tree check and GitHub poll while a review is open
  files.lua                   Changed files list buffer (the builtin file explorer adapter)
  diff.lua                    Side-by-side diff view with extmarks and virtual text
  thread.lua                  Thread/comment buffer for viewing and replying
syntax/
  gh-review-files.vim         Syntax highlighting for the files list
  gh-review-thread.vim        Syntax highlighting for the thread buffer
```

### State management (`state.lua`)

All plugin state lives in module-local variables in `state.lua`, accessed through exported getter/setter functions. This includes:

- **PR metadata**: id, number, title, state, base/head refs and OIDs, head repository owner/name (guarded against `vim.NIL` for deleted forks), merge base OID.
- **Repo info**: owner and name, detected from `git remote get-url origin` or provided via URL argument.
- **Changed files**: list of tables with path, additions, deletions, changeType.
- **Review threads**: indexed by thread ID in a table. Threads are the central data structure — they drive sign placement, files list thread counts, and the thread buffer content.
- **Buffer/window IDs**: files list, left diff, right diff, thread buffer and window.
- **UI state**: current diff path, local checkout flag, pending review ID.

An `ns` namespace (via `nvim_create_namespace`) is exported for extmarks used by `diff.lua` for sign placement and virtual text.

`get_participants()` extracts unique, sorted `author.login` values from all thread comments, used by the thread buffer’s omnifunc for `@`-mention completion.

A `get(t, key, default)` helper handles `vim.NIL` (which `vim.json.decode()` produces for JSON null) by treating it as equivalent to `nil` when checking for missing values.

`reset()` clears everything, called by `:GHReviewClose`.

### Async API layer (`api.lua`)

All external commands run asynchronously via `vim.system()`:

- **`run_cmd_async(cmd, callback)`**: runs an arbitrary command. Callback receives `(stdout, stderr, exit_status)`.
- **`run_async(cmd, callback)`**: prepends `"gh"` to the command. Callback receives `(stdout, stderr)`.
- **`graphql(query, variables, callback)`**: builds the `gh api graphql` command with `-f`/`-F` flags (string vs. JSON), runs it, parses the response, checks for GraphQL errors, and calls back with the parsed table.

All callbacks are wrapped in `vim.schedule()` to ensure Neovim API calls run on the main thread (required by Neovim’s event loop — calling `nvim_*` functions from a `vim.system()` on_exit callback without scheduling would error).

### GraphQL queries (`graphql.lua`)

Constants for all API operations, using `[[ ]]` multiline string literals:

- `QUERY_PR_DETAILS`: fetches PR metadata, files (first 100), review threads (first 100) with comments (first 50), and pending reviews.
- `QUERY_REVIEW_THREADS`: lighter query for refreshing threads only.
- Mutations for: starting a review, submitting a review, creating and submitting a review in one step, adding a thread, replying to a thread, resolving/unresolving threads, deleting a review.

### Opening a PR (`init.lua: open()`)

The `open()` function orchestrates the full startup sequence:

1. **Parse input**: accepts a PR number, a full GitHub PR URL, or nothing (auto-detect from current branch via `gh pr view`). URLs are parsed with Lua patterns to extract owner, repo name, and PR number.

2. **Determine repo**: if a URL specifies a repo, use it; otherwise detect from `git remote get-url origin`. Sets `should_checkout` based on whether the URL’s repo matches the local origin.

3. **Fetch PR details**: GraphQL query for metadata, files, threads. Response is validated before use (guards against missing/empty data).

4. **Checkout decision**:
   - If already on the PR branch — skip straight to loading the UI.
   - If local repo matches — prompt to check out.
   - If different repo or user declines — set `is_local_checkout = false`.

5. **Checkout sequence** (when proceeding):
   - `git fetch origin pull/N/head` (via `run_cmd_async`)
   - `git checkout -B <branch> FETCH_HEAD` (via `run_cmd_async`)
   - `setup_push_tracking()` configures the branch’s remote and merge ref.
   - `load_ui()` is called only **after** checkout completes (or fails), not in parallel with it.

6. **Load UI**: `fetch_merge_base()` then `files.open()`.

### Merge base resolution (`fetch_merge_base()`)

Determines the correct merge base for accurate diffs:

1. Try `git merge-base origin/<base> origin/<head>` locally.
2. If that fails, fall back to the REST API compare endpoint.
3. If both fail, use the base OID as a last resort (with a warning that the diff may be inaccurate).

Doing this after checkout is intentional — the fetch brings down the refs, making the local `git merge-base` more likely to succeed.

### Push tracking (`setup_push_tracking()`)

Configures `git push` to work correctly after checkout:

- **Same-repo PRs**: sets the branch’s remote to `origin`.
- **Fork PRs**: adds a remote for the fork (named after the fork owner), matching the SSH/HTTPS protocol of `origin`. Sets the branch’s remote to the fork remote and merge ref to the fork’s branch.

Each git command checks exit status and warns on failure.

### Files list (`files.lua`)

A bottom split showing changed files with diff stats and thread counts:

```
https://github.com/owner/repo/pull/123: Fix the widget
Files changed (3)

  +12 -3   M  src/main.rs         [2 threads]
  +45 -0   A  src/new_file.rs
  +0  -22  D  src/old_file.rs
```

- Opens in a `botright` split, 12 lines high, with `winfixheight`.
- Buffer type is `nofile` with `bufhidden=hide` (content survives when the window is closed and reopened via toggle).
- `<CR>` opens the side-by-side diff for the file under the cursor.
- Each row starts with the file's viewed icon and sync icon (see "File state" below).
- `<Space>` toggles the viewed state through `review.set_viewed()`.
- `R` runs `review.update()`: pull, refetch, move to the new head.
- `q` / `gf` closes the files list.
- When the files list closes, `wincmd =` equalizes window heights, then a scroll nudge (`Ctrl-E` / `Ctrl-Y`) in each diff window forces scrollbind viewports to update.

### File explorer adapters (`explorer.lua`, `review.lua`)

The changed-files view is pluggable. `config.options.file_explorer` is `"builtin"` or a builder function. `explorer.start()` runs the builder once per review, after the PR loads, passing the `review` module; `explorer.stop()` closes and drops the adapter on `:GHReviewClose`. A builder that errors, or an adapter without `open`, `close`, `toggle` and `refresh`, falls back to `files.lua` with a warning. `reveal(path)` and `is_open()` are optional.

The two directions are kept apart. The plugin calls the adapter only through the `gh_review.FileExplorerAdapter` methods, never through autocmds. The adapter calls the plugin only through `review.lua`, never through `state.lua`, so it cannot leave the review half-changed. Every `review` function is a no-op while no review is open.

`files.lua` is the first adapter. This keeps one code path for both views and proves the interface covers what the built-in list needs. Picker integrations (Snacks, Telescope, neo-tree) live in user configuration, not here, which keeps the plugin free of UI dependencies.

```mermaid
sequenceDiagram
  participant U as User
  participant A as Adapter
  participant R as review.lua
  participant C as Core (diff, state, watch)
  C->>A: open() (review loaded)
  U->>A: confirm a file
  A->>R: open_file(path, {win})
  R->>C: diff.open(path)
  C->>A: reveal(path)
  U->>A: mark selection viewed
  A->>R: set_viewed(paths, true)
  R->>C: optimistic state, one aliased mutation
  C->>A: refresh()
  C-->>C: poll tick / git diff
  C->>A: refresh()
  C->>A: close() (review closed)
```

#### File state

Each file has two independent states, computed in the core so every adapter shows the same thing:

- **`viewed`** (`unviewed` | `viewed` | `dismissed`) is GitHub's `viewerViewedState`. `DISMISSED` is a file marked viewed that a later push changed.
- **`sync`** (`ok` | `remote` | `local`). `remote` means the server head changed the file since the *loaded head*, found with `gh api repos/{o}/{r}/compare/{loaded}...{server}`. `local` means the working tree differs from the loaded head, found with `git diff --name-only <loaded head> -- :(top)<paths>` (checkout workflow only). `local` wins when both apply.

The plugin keeps two heads: the loaded head (`head_oid`), which the diff shows, and the server head (`server_head_oid`). Only `review.update()` moves the loaded head, after a successful `git pull --rebase --autostash`. A refresh never does, so the diff never changes under the user. GitHub cannot report anything about the working tree, which is why `local` needs git.

#### Batched viewed state

GitHub has no batch mutation for viewed state, so `set_viewed` sends one document with an aliased `markFileAsViewed`/`unmarkFileAsViewed` field per file. GitHub may apply some fields before one fails, so on failure each file returns to its previous state (keeping `DISMISSED`) and the PR is refetched to learn the truth.

#### Watching (`watch.lua`)

While a review is open, `watch.lua` runs the `local` check on `BufWritePost`, `FocusGained` and `TermClose` (a pull in another terminal, or in lazygit), and a `vim.uv` timer calls `review.refresh()` every `poll.interval` seconds (default 300). A tick is skipped while Neovim lacks focus, and a refresh that is already running drops the next one. The poll applies threads and viewed states at once, since they change no file content, and announces each new server head once.

### Side-by-side diff (`diff.lua`)

Two vertically split buffers in Neovim’s native diff mode:

- **Left buffer** (`gh-review://LEFT/<path>`): base version at the merge base commit. Always read-only.
- **Right buffer** (`gh-review://RIGHT/<path>`): head version at the PR’s head commit. Editable when `is_local_checkout` is true; read-only otherwise.

#### Content fetching

File content is fetched asynchronously, with a two-step fallback:

1. `git show <ref>:<path>` via `vim.system()` (fast, works when refs are available locally).
2. GraphQL blob query via the GitHub API (works for cross-repo reviews where refs aren’t local).

Both sides are fetched in parallel. `show_diff()` is called via `vim.schedule()` once both complete.

#### Editable buffers (checkout workflow)

When `is_local_checkout` is true, the right buffer is set up with:

- `buftype=acwrite` — Neovim delegates `:w` to the `BufWriteCmd` autocmd.
- `BufWriteCmd` calls `write_buffer()`, which:
  - Writes buffer content to the working tree via `vim.fn.writefile()`.
  - Updates the stored mtime to prevent false external-change detection.
  - Echoes a confirmation message matching Neovim’s native format.
- `FocusGained` / `BufEnter` / `CursorHold` autocmds call `check_external_change()`, which:
  - Compares the file’s current mtime against the stored mtime.
  - If changed, prompts the user to reload.
  - On reload, updates buffer content, runs `diffupdate`, and redraws.

#### Syntax highlighting

`setup_diff_buffer()` sets `syntax=<lang>` based on the file extension, using `syntax=` instead of `filetype=` to avoid triggering FileType autocmds (which would cause LSP/linter plugins to attach). A map covers common extensions; unrecognized extensions fall through to the extension name itself.

That map holds Vim syntax names, not treesitter languages: `tsx` maps to `typescriptreact` where the parser is `tsx`, and `cs` maps to `cs` where the parser is `c_sharp`.

On a local checkout the head buffer is a real file opened with `:edit`, so it has a filetype and Neovim starts treesitter on it, while the base buffer is a scratch buffer carrying only `syntax=`. The two panes would then render identical code through different engines — `@keyword` against `Statement`, `@comment` against `Comment` — which reads as the diff itself being wrong. Because it takes a checkout to happen at all, the symptom looks intermittent.

`sync_highlighting()` mirrors whatever the head pane resolved onto the base pane, asking that buffer for its own `parser:lang()` rather than mapping the extension a second time. When the head pane has no treesitter highlighter it does nothing, so installs that never start treesitter keep both panes on regex syntax loaded from the same syntax file. `vim.treesitter.start()` fires no FileType autocmd, so the scratch buffer still never attracts LSP clients or linters, and it clears `syntax` itself so the base pane is not highlighted twice.

#### Concealing

Syntax concealing (e.g., hiding markdown link URLs) works when `conceallevel` is set and the syntax file defines `conceal` rules. In practice, `foldmethod=diff` with closed folds can sometimes prevent concealing from rendering until folds are cycled.

`show_diff()` works around this by deferring a fold cycle after the initial render: open all folds (`zR`), force a `redraw`, then re-close all folds (`zM`). The redraw between open and close is essential — without it, the workaround has no effect. This runs via `vim.defer_fn(..., 50)` to let the initial diff render complete first. It runs only when folds will actually be closed, since with folds open or disabled there is nothing to repair and the closing `zM` would fight the user.

`:diffthis` sets `foldmethod=diff` itself, along with `foldcolumn`, `scrollbind`, and `cursorbind`. The plugin therefore never sets `foldmethod`; it applies `foldenable` and `foldlevel` after `:diffthis`, which is the only point after which they persist. Disabling folding means setting `foldenable=false` — declining to set `foldmethod` would have no effect at all.

#### Fold guard

Plugins (LSP, linters) may asynchronously override `foldmethod` on diff buffers. A global `OptionSet` autocmd in `plugin/gh_review.lua` restores `foldmethod=diff` at the configured fold level whenever it changes on buffers marked with `vim.b.gh_review_diff`, and likewise restores `foldenable`. Both stand down entirely when the user has set `fold = false`: fighting for an option the user asked the plugin to leave alone is the bug, not the feature.

Note that `OptionSet` does not fire during startup, and `test/run.sh` runs each suite via `nvim -c "luafile ..."`, which executes during startup. The guard tests therefore drive the registered callback with `nvim_exec_autocmds` rather than relying on automatic triggering.

#### Extmarks and virtual text

Review threads are indicated via extmarks (replacing the legacy `sign_define`/`sign_place` API):

- `CT` (blue, `GHReviewThread`) — normal thread (last comment state is `COMMENTED`).
- `CR` (green, `GHReviewThreadResolved`) — resolved thread.
- `CP` (yellow, `GHReviewThreadPending`) — thread with a pending review comment.

Each extmark also carries virtual text at end-of-line showing the first comment’s author and a truncated body (up to 60 characters), highlighted with `GHReviewVirtText` (dim italic). This gives at-a-glance context without opening the thread.

`place_signs()` iterates threads for the current file and places extmarks on the appropriate side (left or right buffer) at the thread’s line number. For outdated threads where `line` is null, it falls back to `originalLine`.

`refresh_signs()` clears the namespace and replaces all extmarks for the current diff path.

#### Floating thread preview

The `K` keymap opens a floating window (`nvim_open_win` with `relative="cursor"`, `border="rounded"`) showing the full thread content at the cursor line. The preview is read-only and closes on `q`, `<Esc>`, or `BufLeave`. Only one preview can be open at a time. This is lighter than `gt` — no split, no reply area.

#### Winbar

Both diff windows display a winbar showing `PR #N · path · base/head (short OID)`, providing persistent context about what’s being reviewed.

#### Keymaps

All keymaps include `desc` fields, making them discoverable via which-key.nvim and `:map`.

| Key   | Action                                              |
|-------|-----------------------------------------------------|
| `gt`  | Open thread at cursor line                          |
| `gc`  | Create new comment (visual mode: multi-line)        |
| `gs`  | Create suggestion (right buffer only, visual: range) |
| `]t`  | Jump to next thread sign                            |
| `[t`  | Jump to previous thread sign                        |
| `K`   | Preview thread at cursor (floating window)          |
| `gf`  | Toggle the files list                               |
| `gF`  | Go to file at cursor line (checkout only)           |
| `q`   | Close the diff view                                 |

### Thread buffer (`thread.lua`)

A horizontal split at the bottom for viewing and replying to threads:

```
Thread on src/main.rs:42  [Active]
────────────────────────────────────────────────────────────
  42 + │ let x = foo();
────────────────────────────────────────────────────────────

alice (2025-01-15):
  Looks good

── Reply below (Ctrl-S to submit, Ctrl-R to resolve, Ctrl-Q to cancel) ──

```

#### Layout

- Opens in a `botright` split, 15 lines high, with `winfixheight`.
- The header area (everything above the reply separator) is **read-only**, enforced by a `CursorMoved`/`CursorMovedI` autocmd that toggles `nomodifiable` based on cursor position relative to `vim.b.gh_review_reply_start`.
- The reply area (below the separator) is editable.
- Buffer type is `acwrite` so `:w` submits the reply.

#### Code context

The thread buffer shows the code line(s) being commented on, pulled from the left or right diff buffer depending on the thread’s `diffSide`. Lines are prefixed with `+` (right/head) or `-` (left/base) and the line number. Multi-line threads show the full range from `startLine` to `line`.

#### Submitting replies

Three paths depending on context:

1. **New thread**: `addPullRequestReviewThread` mutation. If a pending review is active, the thread is attached to it.
2. **Reply with active review**: `addPullRequestReviewComment` mutation using the pending review ID.
3. **Standalone reply** (no pending review): first tries the REST API (`POST .../comments/<id>/replies`). If that fails (e.g., node ID not accepted), falls back to creating a temporary review, adding the comment, and immediately submitting it as `COMMENT`.

#### Keymaps

| Key      | Action                                       |
|----------|----------------------------------------------|
| `Ctrl-S` | Submit reply (works in normal and insert mode) |
| `Ctrl-R` | Toggle resolved/unresolved                   |
| `ge`     | Edit the comment under the cursor            |
| `gD`     | Delete the comment under the cursor          |
| `q`      | Close thread buffer                          |
| `Ctrl-Q` | Close thread buffer (works in insert mode)   |

#### Editing and deleting comments

`build_lines()` records the line range of every rendered comment in `comment_ranges`, so `ge`/`gD` find the comment under the cursor. Permission comes from the `viewerCanUpdate`/`viewerCanDelete` fields of the comment, not from its author, because anyone with write access can change comments by other people.

Edit mode is module state (`editing`, which holds the id, original body, and author of the comment). While it is set, the separator reads `── Editing <author>'s comment (...) ──` and `submit_reply()` sends `updatePullRequestReviewComment` instead of a reply. Edit mode ends when the buffer closes or after a successful save.

After `deletePullRequestReviewComment` or a successful edit, `refresh_threads(on_done)` fetches the threads again and `redraw()` redraws the buffer in place. The delete payload does not include the thread. GitHub does not document what happens to a thread when its root comment is deleted. Thus the plugin always fetches the threads again and does not patch the state locally.

`redraw()`:

- keeps unsent text below the separator
- ends edit mode if the edited comment is deleted
- closes the buffer if the thread has no comments

The plugin tracks the pending review from the server, not from its own calls. If you create a thread without `:GHReviewStart`, GitHub opens a pending review. When you delete the last comment of that review, GitHub removes the review. Thus `submit_new_thread()` adopts the review that GitHub returns with the new comment. Every `refresh_threads()` call reads `reviews(states: PENDING)` again through `state.sync_pending_review()`.

#### @-mention completion

The thread buffer sets `omnifunc` to a custom function that completes `@`-mentions from thread participants. `state.get_participants()` provides the candidate list. Users trigger completion with `Ctrl-X Ctrl-O` (standard Neovim omni-completion).

#### Reactions

Comment reactions from GitHub are displayed after each comment body as emoji with counts (e.g. 👍 3  🎉 1). The `reactionGroups` field is fetched in the GraphQL queries and rendered by `format_reactions()` in both `thread.lua` (thread buffer) and `diff.lua` (floating preview). Reactions are read-only.

### Statusline component

`require("gh_review").statusline()` returns an empty string when no review is active, or a summary like `PR #42 · reviewing · 4 threads`. Users can integrate this into their statusline plugin (lualine, heirline, etc.).

### `vim.ui.select` / `vim.ui.input`

All user prompts (submit review action, review body, discard confirmation, checkout confirmation, external file change reload) use `vim.ui.select` and `vim.ui.input` instead of `vim.fn.inputlist()` / `vim.fn.input()`. This means plugins like dressing.nvim or fzf-lua that override `vim.ui` hooks will automatically provide their enhanced UIs for these prompts.

### Review lifecycle

- **`:GHReviewStart`**: creates a pending review via `addPullRequestReview`. All subsequent comments and replies are attached to this review. This is optional — `:GHReviewSubmit` works without it.
- **`:GHReviewSubmit`**: prompts for action (Comment / Approve / Request changes) and optional body. If a pending review is active, submits it via `submitPullRequestReview`. If no pending review exists, creates and submits a review in one step via `addPullRequestReview` with an `event` parameter.
- **`:GHReviewDiscard`**: prompts for confirmation, then deletes the pending review and all its pending comments via `deletePullRequestReview`.

If a pending review already exists on the PR (from a previous session or the GitHub web UI), it is detected during `set_pr()` and reused.

### Window management

Closing the files list or thread buffer frees vertical space. The plugin:

1. Calls `wincmd =` to equalize window heights.
2. Visits each diff window and performs a scroll nudge (`Ctrl-E` / `Ctrl-Y`) to force Neovim to recompute the visible area in scrollbind/diff mode. Without this nudge, the viewport shows blank space where the closed window was.

`:GHReviewClose` tears down everything: closes the thread buffer, diff view, and files list; wipes all `gh-review://` buffers; resets state.

## Testing

Tests run in headless Neovim (`nvim --clean --headless`) and use a custom `run_test()` harness that wraps each test function in `pcall()` to capture errors. Test files:

| File                  | Coverage                                              |
|-----------------------|-------------------------------------------------------|
| `test_state.lua`      | State setters/getters, set_pr, threads, reset, get_participants |
| `test_config.lua`     | Config defaults, merging, validation, keymap helpers, fold modes |
| `test_diff_logic.lua` | Extmark placement, sign types, mtime tracking         |
| `test_ui.lua`         | Files list rendering, toggle, close, keymaps          |
| `test_thread.lua`     | Thread buffer rendering, metadata, close, omnifunc, comment edit/delete |
| `test_navigation.lua` | Extmark placement across sides, refresh, edge cases   |
| `test_graphql.lua`    | GraphQL constant structure validation                 |
| `test_open.lua`       | URL/number parsing                                    |

Headless Neovim constraints:
- `startinsert` crashes in headless mode; tests pass body content directly to `open_new()` instead.
- `vim.o.hidden = true` is needed so tests can switch away from modified buffers without triggering E37.
- `bufhidden=hide` is needed to keep buffer content alive when switching windows.
