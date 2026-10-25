# CL-71 — Assistente financeiro: núcleo com Claude API e ferramentas de leitura

Parent of CL-74 (API client), CL-75 (persistence), CL-76 (read-only tools) and
CL-77 (loop and `ask/4`), all `done` and merged to `master`. This spec covers
only what is still missing once those four parts are put together. CL-72
(panel) and CL-73 (screen context) are separate tasks.

**Before anything else:** this task's branch (`meridian/CL-71`) was cut at
`14daf21` (CL-69) and does not contain CL-74..CL-77. Merge `master` into it
first. It has no commits of its own, so this is a fast-forward.

## Scope

Each part was tested on its own. `ask/4` has only been run against
`CashLens.Assistant.ClientMock`, and `AnthropicClient` only by itself. This
task proves the whole core works end to end and closes the gaps between the
operator's request and what the parts delivered.

Covered:

1. **End-to-end over the real client.** `ask/4` is tested with the
   `:assistant_client` config pointed at `CashLens.Assistant.AnthropicClient`
   (fake key, HTTP sent to the existing `Req.Test` stub). These tests prove that
   the request `Prompt` builds is what goes over the wire, and that the
   decoded HTTP responses drive the loop correctly.
2. **No raise, and Sentry only for unexpected failures, at the `ask/4`
   level.** Today `ask/4` can still raise when anything inside the loop throws,
   for example a database error from `append_message` or a client
   implementation that raises. It also reports nothing to Sentry for
   `:storage_failed`. After this task:
   - any exception raised while `ask/4` is answering comes back as
     `{:error, :unexpected}`. Messages saved before it stay saved;
   - such an exception and a `:storage_failed` each produce one `:error` log
     line and one Sentry event. Both carry only the conversation id and the
     exception module (or the changeset error keys). They never carry the
     exception message, message content or amounts, because exception
     messages can embed query parameters;
   - client reasons are not reported again, because `AnthropicClient` already
     reports the ones it should. `:no_credits`, `:rate_limited`,
     `:unavailable`, `:timeout`, `:disabled`, `:max_iterations`, `:not_found`
     and `:empty_message` produce no Sentry event from `ask/4`.
3. **A way to use the core before the panel exists.** A new
   `mix cash_lens.assistant.ask [--user <email>] "<question>"` task starts the
   app and resolves the user with `CashLens.Ownership.operator_user!/1`, like
   the other mix tasks. It then calls `start_conversation/1` and
   `ask/4` (no screen context):
   - on `{:ok, message}` it prints the message's text blocks, in order, to
     stdout. A truncated reply ends with its notice, which is already one of
     those blocks;
   - on `{:error, reason}` it fails with `Mix.raise` and a message naming the
     reason. For `:disabled`, the message also says to set
     `ANTHROPIC_API_KEY`.

   Each run is a new conversation, saved like any other. CL-72's panel will
   list these runs.
4. **Configuration is documented where it is set.** The operator said the key
   may live in `.env` (loaded by `./run`) or in `dev.env` (the compose
   `env_file`). Both already work, because `config/runtime.exs` reads the
   variables in every environment. `.env.example` gains commented
   `ANTHROPIC_API_KEY=` and `ANTHROPIC_MODEL=` lines. A short comment says the
   key is optional (without it the assistant is disabled), the model defaults
   to `claude-opus-5-5`, and the same two lines go in `dev.env` for the
   compose stack.

Not covered:

- The panel, the user-facing Portuguese text for each error, and running
  `ask/4` asynchronously: CL-72. Building `screen_context`: CL-73.
- Any change to the client's retry or classification policy, the tool
  catalogue, the schema, or the system prompt's wording. Those belong to
  CL-74..CL-77 and are relied on, not reopened.
- The `/privacy` notice telling users their questions and tool results are
  sent to Anthropic. That notice is user-facing text and belongs with the
  panel (CL-72), when the assistant becomes reachable by a user.
- Streaming, token or cost accounting, and exposing `usage` from responses.

## Approach

Files touched:

- `lib/cash_lens/assistant.ex`: `ask/4` rescues exceptions raised while
  answering, and logs and reports them (and `:storage_failed`) as in Scope 2.
  The pinned user is still released.
- `lib/cash_lens/assistant/conversation_loop.ex`: only if needed to report
  `:storage_failed` where it is detected rather than in `ask/4`. Choose one
  place to report it, never both.
- `lib/mix/tasks/cash_lens.assistant.ask.ex`: new mix task (Scope 3), with a
  `@shortdoc` and a moduledoc giving the usage.
- `.env.example`: the two commented variables and their comment (Scope 4).
- `test/cash_lens/assistant/end_to_end_test.exs`: new, `async: false`,
  `DataCase`. It points `:assistant_client` at `AnthropicClient`, sets a
  fake `:api_key`, and deletes `:model` from the `AnthropicClient` config,
  restoring all three in `on_exit`. `config/runtime.exs` writes `:model` in
  every environment, test included, from `ANTHROPIC_MODEL` when the shell
  exports it; deleting it makes the client's built-in default
  (`claude-opus-5-5`, in its `@defaults`) apply whatever the environment
  holds, so the model assertion is deterministic. A `Req.Test` stub serves the
  scripted responses and records each request, with its headers and decoded
  body. It uses real CL-76 tools over fixture data and `Sentry.Test` to
  capture events.
- `test/cash_lens/assistant/ask_test.exs`: the new raise and Sentry cases
  (`ClientMock`).
- `test/mix/tasks/cash_lens_assistant_ask_test.exs`: new. It uses
  `ClientMock` and `ExUnit.CaptureIO`.
- `docs/behavior.md`: the lines under Behavior changes, in a new
  "Financial assistant" area.
- `AGENTS.md`: one line for the new mix task in the `lib/mix/tasks/` entry.

Test criteria:

- `end_to_end_test.exs`:
  - `"ask/4 runs a tool round trip over the Anthropic client"`. The stub
    answers `tool_use` for `list_accounts`, then `end_turn`. Expect exactly
    two HTTP requests. The second request's last message is a `user` turn
    with a `tool_result` for that `tool_use_id`, and its content decodes to
    the fixture account. `{:ok, %Message{role: "assistant"}}` is returned and
    four messages are saved.
  - `"the wire request carries the headers, model and cache_control"`. The
    first request has the `x-api-key` (the fake key) and
    `anthropic-version: 2023-06-01` headers. Its `model` is exactly
    `claude-opus-5-5`, even when the shell running the suite exports
    `ANTHROPIC_MODEL` (the setup above removes the configured model). The
    system text equals `docs/tasks/assistant-system-prompt.md`, and
    `cache_control` appears on the system block and on the last tool only.
  - `"an insufficient-credit 400 through ask/4 returns :no_credits once and
    reports nothing"`. The stub returns `400 invalid_request_error`
    "Your credit balance is too low…". Expect one request,
    `{:error, :no_credits}`, the user message kept, and no Sentry event.
  - `"a 529 mid-loop through ask/4 returns :unavailable and keeps the saved
    messages"`. The stub returns `tool_use`, then 529 on every retry. Expect
    `1 + 1 + max_unavailable_retries` requests and `{:error, :unavailable}`.
    The user, assistant and tool_result messages stay saved, and a following
    `ask/4` sends a valid request.
- `ask_test.exs`:
  - `"an exception inside the loop returns :unexpected and reports it
    without content"`. The mock raises a `RuntimeError` whose message
    contains a sentinel string. `ask/4` returns `{:error, :unexpected}` and
    does not raise. Expect one Sentry event, and neither the event nor the
    captured log contains the sentinel.
  - `"storage_failed is reported to Sentry"`.
  - `"client reasons produce no Sentry event from ask/4"`, with one case per
    reason in Scope 2's last bullet that the mock can return.
- `cash_lens_assistant_ask_test.exs`:
  - `"prints the assistant's answer"`;
  - `"raises naming the reason when the assistant is disabled"`;
  - `"uses the user given by --user"`.

`mix precommit` passes. That covers format, `credo --strict` and the full
suite.

## Behavior changes

- added: Financial assistant — `mix cash_lens.assistant.ask` asks the read-only financial assistant a question from the command line and prints its answer. (`test/mix/tasks/cash_lens_assistant_ask_test.exs`) (CL-71)
- added: Financial assistant — Without `ANTHROPIC_API_KEY` the assistant is disabled: nothing is sent to Anthropic and nothing is saved. (`test/cash_lens/assistant/ask_test.exs`) (CL-71)
- added: Financial assistant — A failed question returns a typed error and never crashes; only unexpected failures are reported to Sentry. (`test/cash_lens/assistant/end_to_end_test.exs`) (CL-71)

## Expected Results

- [ ] `ask/4` completes a `tool_use` → `tool_result` → final-answer round trip through `AnthropicClient` against a `Req.Test` stub, in the passing test "ask/4 runs a tool round trip over the Anthropic client".
- [ ] The HTTP request carries the API-key and version headers, the default model `claude-opus-5-5`, and `cache_control` on the system block and the last tool only, in the passing test "the wire request carries the headers, model and cache_control".
- [ ] An insufficient-credit 400 makes `ask/4` return `{:error, :no_credits}` after one request with no Sentry event, in the passing test "an insufficient-credit 400 through ask/4 returns :no_credits once and reports nothing".
- [ ] A 529 after a tool round makes `ask/4` return `{:error, :unavailable}` with the earlier messages still saved, in the passing test "a 529 mid-loop through ask/4 returns :unavailable and keeps the saved messages".
- [ ] An exception inside the loop makes `ask/4` return `{:error, :unexpected}` with one Sentry event and no exception message in the logs or the event, in the passing test "an exception inside the loop returns :unexpected and reports it without content".
- [ ] `mix cash_lens.assistant.ask --user <email> "<question>"` prints the assistant's answer text to stdout, in the passing test "prints the assistant's answer".
- [ ] `.env.example` contains commented `ANTHROPIC_API_KEY=` and `ANTHROPIC_MODEL=` lines.
- [ ] [operator] With the real key in `.env`, `mix cash_lens.assistant.ask --user <your email> "Onde posso economizar este mês?"` prints a Portuguese answer quoting amounts that match your own data on the Cash Lens screens.

## Operator Results Coverage

The task arrived with no `expected_results`. The operator's request (the
justification, items 1–6) is covered as follows:

| Request item | Delivered by | Closed here |
|---|---|---|
| (1) Req client, key and model from `runtime.exs`, disabled without key, Mox | CL-74 | `.env.example` (Scope 4); end-to-end tests over the real client (Scope 1) |
| (2) Tool-use loop with an iteration limit | CL-77 | Round trip over the wire (Scope 1) |
| (3) Read-only, user-scoped tools; no bank names | CL-76 | Used for real in the end-to-end tests |
| (4) Approved system prompt | CL-77 | System text checked on the wire (Scope 1) |
| (5) Tables, Ownership, Privacy, RLS, `ask/4`, prompt caching | CL-75, CL-77 | `cache_control` checked on the wire (Scope 1) |
| (6) Typed errors, never crash, Sentry only for unexpected | CL-74, CL-77 | Rescue and Sentry at `ask/4` (Scope 2); credit and 529 paths end to end |

## Out of Scope

See "Not covered" above. No UI changes, so there is no mock.
