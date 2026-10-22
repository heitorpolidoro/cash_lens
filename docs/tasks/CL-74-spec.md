# CL-74 — Add Anthropic Messages API client with typed errors

Part of CL-71 (financial assistant core). Siblings: CL-75 (persistence), CL-76
(read-only tools), CL-77 (conversation loop and `ask/4`, blocked by this task).

## Scope

A single-call client for the Anthropic Messages API (`POST /v1/messages`),
built on `Req` (already a dependency; there is no official Elixir SDK), behind
a behaviour that CL-77 mocks with Mox. Every failure comes back as one atom
from a closed set, never as a raise, so nothing above it can show a crash or
stacktrace.

Covered:

1. **Configuration** — `config/runtime.exs` reads `ANTHROPIC_API_KEY` and
   `ANTHROPIC_MODEL` in **every** environment (the app runs locally from
   `.env` via `./run`; it is not prod-only like `DATABASE_URL`). The model
   defaults to `claude-opus-5-5`. A missing or blank key is not an error: the
   app boots and the client is disabled.

   The key is written to config **only when `ANTHROPIC_API_KEY` is
   non-blank** (operator decision, option (b)). When the variable is unset or
   blank, runtime.exs writes nothing for the key, so the default from
   `config/config.exs` (`nil`) stands. The model is always written. This
   guard is not specific to any environment. The read sits outside the
   `:prod` block and runs in dev, test and prod alike, so "in every
   environment" still holds.

   Tests never use the real key. runtime.exs runs after `config/test.exs`, so
   a developer who exports their real `.env` before `mix test` gets the real
   key in app config. Two things keep it from mattering. First,
   `AnthropicClientTest` sets its own fake key with `Application.put_env` in
   `setup` and restores the previous value in `on_exit`. Second, every other
   test reaches the client only through `ClientMock`, and the
   `AnthropicClient` request is routed to a `Req.Test` stub in test config. So
   no request can leave the machine, whatever the key holds.
2. **Behaviour + facade** — `CashLens.Assistant.Client` defines the callbacks
   `enabled?/0` and `create_message(params, opts)`, which returns
   `{:ok, response_body_map}` or `{:error, reason}`. The facade dispatches to
   the implementation named by `config :cash_lens, :assistant_client`
   (same pattern as `:pdf_converter`). Test config points it at
   `CashLens.Assistant.ClientMock` (`Mox.defmock` in `test/test_helper.exs`).
3. **Implementation** — `CashLens.Assistant.AnthropicClient` sends the
   caller's `params` map as the JSON body (passing through `system`, `tools`,
   `messages`, `max_tokens` and any `cache_control` blocks untouched), fills in
   `model` from config when the caller omits it, and sends the `x-api-key` and
   `anthropic-version: 2023-06-01` headers. Req's own retry is turned off
   (`retry: false`); retrying is this module's policy, below. A 200 returns the
   decoded body as is — `stop_reason` (including `max_tokens`) is the caller's
   concern (CL-77).
4. **Error classification** — the closed set of reasons:

   | Response | Reason | Retry |
   |---|---|---|
   | key missing/blank (no request sent) | `:disabled` | no |
   | 400 `invalid_request_error` whose message mentions the credit balance (case-insensitive match on "credit balance"); any 402; any `billing_error` type | `:no_credits` | no |
   | 429 / `rate_limit_error` | `:rate_limited` | up to 3 retries, waiting the `retry-after` seconds; header absent → exponential backoff; header above the 30 s cap → give up at once |
   | 529 `overloaded_error`, any 5xx | `:unavailable` | up to 2 retries, exponential backoff (1 s, 2 s) |
   | 401, 403 | `:auth` | no |
   | `Req.TransportError` (timeout, refused, closed, DNS) | `:timeout` | no |
   | any other 400 | `:invalid_request` | no |
   | anything else (other 4xx, undecodable body) | `:unexpected` | no |

   Retry counts, backoff base and the retry-after cap live in app config so
   tests can shrink them. The wait itself goes through an injectable sleep
   function (config key, defaulting to `Process.sleep/1`) so tests assert the
   requested delays without waiting.
5. **Logging and Sentry** — every failure logs one line at `:warning` with the
   reason, HTTP status, Anthropic `error.type` and the `request-id` response
   header. The log line never contains the API key, the request body
   (messages, system prompt, tool results — i.e. financial data) or the
   response's message text. Logging stays at `:warning` on purpose: the
   `Sentry.LoggerHandler` installed in `CashLens.Application` would otherwise
   report every `:error` log. Sentry reporting is explicit instead
   (`Sentry.capture_message` with reason, status, error type and request-id as
   extra data, no content) and happens **only** for `:auth`, `:invalid_request`
   and `:unexpected`. `:no_credits`, `:rate_limited`, `:unavailable`,
   `:timeout` and `:disabled` are expected operating conditions and are not
   reported.

Not covered (other tasks):

- the tool-use loop, iteration limit, `max_tokens` truncation notice, prompt
  construction, prompt caching placement, `ask/4` and turning reasons into
  Portuguese UI text — CL-77;
- persistence — CL-75; tools — CL-76; UI — CL-72/CL-73;
- streaming responses, the Batches/Files/Models APIs, and token counting.

## Approach

Files touched:

- `lib/cash_lens/assistant/client.ex` — new: behaviour, reason type spec, and
  the facade functions dispatching to the configured implementation.
- `lib/cash_lens/assistant/anthropic_client.ex` — new: Req request, response
  classification, retry policy, logging and Sentry reporting.
- `config/config.exs` — `:assistant_client` default implementation, the base
  URL, the API key default `nil`, and the retry/backoff/timeout defaults.
- `config/runtime.exs` — outside the `:prod` block: set the API key only when
  `ANTHROPIC_API_KEY` is non-blank; always set the model from
  `ANTHROPIC_MODEL` (default `claude-opus-5-5`).
- `config/test.exs` — `:assistant_client` → `CashLens.Assistant.ClientMock`;
  the Anthropic client routed to a `Req.Test` plug stub; near-zero backoff.
  No key here: tests set their own (see Scope 1).
- `test/test_helper.exs` — `Mox.defmock(CashLens.Assistant.ClientMock, for: CashLens.Assistant.Client)`.
- `test/cash_lens/assistant/anthropic_client_test.exs` — new, see below.
- `test/cash_lens/assistant/client_test.exs` — new: facade dispatches to the
  Mox mock.
- `AGENTS.md` — add `ANTHROPIC_API_KEY`/`ANTHROPIC_MODEL` to the env-var list
  and the client to the file map and the "Outbound HTTP" row.

Test criteria (`AnthropicClientTest`, using `Req.Test` stubs — the suite never
opens a socket to `api.anthropic.com`, and with the test config no code path
can reach it). `setup` puts a fake key (for example `"sk-ant-test-fake"`) with
`Application.put_env` and its `on_exit` restores the previous value, so a real
key exported in the shell is never used:

- `"returns {:error, :disabled} without a request when no key is configured"`
  — key `nil` and `""`, each set with `put_env` inside the test; `enabled?/0`
  is false; the stub is never called.
- `"runtime config reads the key and defaults the model"` — following
  `error_tracking_test.exs`: `Config.Reader.read!("config/runtime.exs", env: :dev)`
  and again with `env: :test`, restoring the env vars afterwards. With
  `ANTHROPIC_API_KEY` set, the result holds that key. With it unset or `""`,
  reading does not raise and the result has no key entry. In every case the
  model is `ANTHROPIC_MODEL` when set and `claude-opus-5-5` otherwise.
- `"200 returns the decoded body and sends model, key and version headers"`.
- `"insufficient credit balance returns :no_credits without retry"` — 400
  credit message, 402, and `billing_error`; stub called exactly once each.
- `"429 waits retry-after and returns :rate_limited after the retry limit"` —
  recorded sleeps equal the header values; call count = 1 + limit; a later
  200 within the limit returns `{:ok, _}`; a header above the cap gives up
  after one call.
- `"529 and 5xx back off exponentially then return :unavailable"` — recorded
  sleeps double; call count = 1 + limit.
- `"401 and 403 return :auth"`, `"transport errors return :timeout"`
  (`Req.Test.transport_error/2` with `:timeout` and `:econnrefused`),
  `"other 400s return :invalid_request"`.
- `"failure logs carry type and request-id but no key or content"` —
  `capture_log`: contains the reason and request-id; does not contain the
  fake key or a marker string placed in the request's message content.
- `"only unexpected failures reach Sentry"` — `Sentry.Test`: `:auth` and
  `:unexpected` produce one report each; `:no_credits` and `:rate_limited`
  produce none. This module is `async: false` (Sentry collection is global).

`mix test`, `mix credo --strict` and `mix format --check-formatted` pass.

## Behavior changes

none — the client is internal; nothing user-visible changes until CL-77/CL-72
expose the assistant, and those tasks add the registry lines.

## Expected Results

- [ ] With `ANTHROPIC_API_KEY` unset or blank the app boots, `enabled?/0` is false, and `create_message/2` returns `{:error, :disabled}` without sending a request (test passes).
- [ ] `config/runtime.exs` reads `ANTHROPIC_API_KEY` and `ANTHROPIC_MODEL` in every environment, with the model defaulting to `claude-opus-5-5` (runtime-config test passes).
- [ ] `CashLens.Assistant.Client` is a behaviour with `CashLens.Assistant.ClientMock` defined in `test/test_helper.exs`, and the test config routes HTTP to a `Req.Test` stub so no test reaches the real API.
- [ ] An insufficient-credit 400, a 402 and a `billing_error` each return `{:error, :no_credits}` after exactly one request (test passes).
- [ ] A 429 retries waiting the `retry-after` value up to the configured limit, then returns `{:error, :rate_limited}` (test passes).
- [ ] A 529 or 5xx retries with doubling backoff up to the limit, then returns `{:error, :unavailable}` (test passes).
- [ ] 401/403 return `{:error, :auth}` and transport failures return `{:error, :timeout}` (tests pass).
- [ ] Failure logs contain the error type and request-id but not the API key or message content, and only `:auth`, `:invalid_request` and `:unexpected` produce a Sentry report (log and `Sentry.Test` tests pass).

## Operator Results Coverage

The task arrived with seven results; each is kept in meaning.

| Original result | Spec section | Returned result |
|---|---|---|
| No key → boots, disabled, `{:error, :disabled}` | Scope 1, 4 | 1 |
| runtime.exs reads key and model, default `claude-opus-5-5` | Scope 1 | 2 |
| Behaviour + Mox mock, no test calls the real API | Scope 2, Test criteria | 3 |
| credit 400 / billing_error / 402 → `:no_credits`, no retry | Scope 4 | 4 |
| 429 retry-after → `:rate_limited`; 529/5xx backoff → `:unavailable` | Scope 4 | 5, 6 (split) |
| 401/403 → `:auth`; timeout/network → `:timeout` | Scope 4 | 7 |
| Logs type + request-id, no key/content; Sentry only for unexpected | Scope 5 | 8 |

## Out of Scope

See "Not covered" above. No UI, so no mock.
