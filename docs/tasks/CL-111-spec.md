# CL-111 — Dev: quiet per-query SQL logging in the terminal

## Scope

`config/dev.exs` configures `CashLens.Repo` with `stacktrace: true` and leaves
Ecto's default query logging on (`log: :debug`), while the dev logger runs at
debug. Every query — including the RLS wrapper's `BEGIN`/`set_config`/`COMMIT`
— is printed with its stacktrace to the terminal running `./run`; a `/transfers`
visit prints thousands of entries (2026-11-19 slowness investigation).

This task makes per-query SQL logging **opt-in** in dev, behind the env var
`CASH_LENS_SQL_LOG`:

- unset (default) or any value other than `1`/`true`: the Repo logs no
  queries (`log: false`) and collects no stacktraces (`stacktrace: false`);
- `CASH_LENS_SQL_LOG=1` (or `true`): today's behaviour — `log: :debug`,
  `stacktrace: true`.

Request logs (Phoenix endpoint `GET /… / Sent 200`, LiveView mount/event logs)
stay visible: the Logger level and formatter are not changed.

Not included: the `/transfers` and installments N+1 fixes, the RLS round-trips,
`CashLens.MigrationRepo` logging (it only runs migrations at `./run` startup),
test or prod configuration, and changing the global Logger level.

## Approach

**Behavior.** `config/dev.exs` reads `CASH_LENS_SQL_LOG` once, at config
evaluation (each `mix phx.server` / `iex -S mix phx.server` boot, so no
recompile is needed to toggle it), and derives the Repo's `log` and
`stacktrace` options from it as above. `./run` sources `.env` before starting
Phoenix, so the variable can be set in the shell (`CASH_LENS_SQL_LOG=1 ./run`)
or in `.env`.

**Files touched.**
- `config/dev.exs` — `CashLens.Repo` block: replace the fixed
  `stacktrace: true` with env-driven `log` and `stacktrace` values, with a
  short comment naming the env var and why it is off by default.
- `.env.example` — a commented-out `CASH_LENS_SQL_LOG=1` line with a one-line
  explanation.
- `AGENTS.md` — under "Running the app and the tests", a short paragraph
  documenting `CASH_LENS_SQL_LOG` (default off, `=1` restores per-query SQL
  with stacktraces).
- `README.md` — one line in "Running locally" pointing at the same variable.
- `test/cash_lens/dev_sql_log_config_test.exs` (new) — config test, following
  the precedent of `test/cash_lens/error_tracking_test.exs`, which reads
  `config/dev.exs` with `Config.Reader.read!("config/dev.exs", env: :dev)`.
  `async: false`; it sets/deletes the env var and restores the previous value
  in `on_exit`.

**Test criteria.** The new test reads `config/dev.exs` three times: env var
unset → Repo `log: false` and `stacktrace: false`; `CASH_LENS_SQL_LOG=1` →
`log: :debug` and `stacktrace: true`; `CASH_LENS_SQL_LOG=0` → same as unset.
The full suite (`mix test`), `mix format --check-formatted` and `mix credo`
stay green.

## Behavior changes

none

## Acceptance Criteria

- [ ] **AC-1** — Running `./run` without any extra setting and loading a page
  prints request logs but no per-query SQL lines or query stacktraces.
- [ ] **AC-2** — Setting `CASH_LENS_SQL_LOG=1` before `./run` brings back the
  per-query SQL logs with stacktraces.
- [ ] **AC-3** — A developer can find the variable and what it does in the
  project docs.

## Technical Criteria

- [ ] **TC-1** → AC-1 — `test/cash_lens/dev_sql_log_config_test.exs` "SQL
  logging is off by default" passes: with `CASH_LENS_SQL_LOG` unset,
  `Config.Reader.read!("config/dev.exs", env: :dev)[:cash_lens][CashLens.Repo]`
  has `log: false` and `stacktrace: false`.
- [ ] **TC-2** → AC-1 — The same test file asserts `CASH_LENS_SQL_LOG=0`
  yields `log: false`, `stacktrace: false`.
- [ ] **TC-3** → AC-2 — `test/cash_lens/dev_sql_log_config_test.exs` "SQL
  logging is enabled by CASH_LENS_SQL_LOG=1" passes: Repo config has
  `log: :debug` and `stacktrace: true`.
- [ ] **TC-4** → AC-3 — `AGENTS.md` and `README.md` each contain
  `CASH_LENS_SQL_LOG`, and `.env.example` contains a commented
  `CASH_LENS_SQL_LOG=1` line.
- [ ] **TC-5** → AC-1 — `config/dev.exs` no longer contains an unconditional
  `stacktrace: true` for `CashLens.Repo`; `mix test`, `mix format
  --check-formatted` and `mix credo` pass.

## Expected Results

- [ ] With `CASH_LENS_SQL_LOG` unset, `config/dev.exs` gives `CashLens.Repo` `log: false` and `stacktrace: false`, so `./run` plus a page load prints no per-query SQL lines.
- [ ] With `CASH_LENS_SQL_LOG=1`, `config/dev.exs` gives `CashLens.Repo` `log: :debug` and `stacktrace: true`, restoring per-query SQL logs with stacktraces.
- [ ] `test/cash_lens/dev_sql_log_config_test.exs` passes, covering unset, `0` and `1`.
- [ ] `CASH_LENS_SQL_LOG` is documented in `AGENTS.md` and `README.md`, and appears commented in `.env.example`.
- [ ] Request logs (`GET /…` / `Sent 200`) still appear in the `./run` terminal with the variable unset.

## Operator Results Coverage

| Original result | Covered by |
|---|---|
| With default env, `./run` + page load prints no per-query SQL lines. | Scope, AC-1 / TC-1, TC-2, TC-5; Expected Results 1 and 5 |
| Setting the documented env var restores per-query SQL logs with stacktraces. | Scope, AC-2 / TC-3; Expected Result 2 |
| The env var is documented in README or AGENTS.md. | Files touched, AC-3 / TC-4; Expected Result 4 |

## Out of Scope

N+1 query fixes on `/transfers` and installments, RLS round-trip reduction,
MigrationRepo logging, test/prod config, the global Logger level.
