# CL-81 — Implement CL-71 spec deliverables: ask/4 rescue, assistant.ask mix task, end-to-end tests, docs

Child of CL-71. CL-71 failed QA because its branch held only its spec
(`docs/tasks/CL-71-spec.md`, on branch `meridian/CL-71`) and none of the
deliverables. This task builds those deliverables. The CL-71 spec stays the
design reference, and this spec restates what is needed so it can be built
from this file alone.

**Branch base:** `meridian/CL-81` was cut from `master` at `faa4dec` and
already contains CL-74..CL-77 (`git merge-base --is-ancestor master HEAD`
holds). The "merge master first" step in the task is therefore already
satisfied. If `master` moves before work starts, merge it again.

## Scope

Covered:

1. **End-to-end tests over the real client.** `ask/4` is exercised with
   `:assistant_client` set to `CashLens.Assistant.AnthropicClient`, a fake
   key, and HTTP served by the existing `Req.Test` stub
   (`config/test.exs` already routes the client there). The tools are the
   real CL-76 tools, run over fixture data. No production code changes for
   this part.
2. **`ask/4` never raises, and Sentry hears only about unexpected
   failures.**
   - Any exception raised while `ask/4` is answering is rescued and
     returned as `{:error, :unexpected}`. Examples are a client
     implementation that raises, or a database error from `append_message`.
     Messages saved before the exception stay saved, because each append is
     its own transaction and there is no outer one. The pinned user is
     still released: `Repo.with_user/2` already does this in `after`.
     Only `rescue` is required. Exits and throws are not caught.
   - A rescued exception produces exactly one `:error` log line and one
     Sentry event. Both carry only the conversation id and the exception
     module name. They never carry the exception message, message
     content, amounts or a stacktrace with arguments. Report with
     `Sentry.capture_message/2` and `extra`, not
     `Sentry.capture_exception/2`, because that one sends the message. The
     log line must not carry `crash_reason` metadata, because then
     `Sentry.LoggerHandler` (`lib/cash_lens/application.ex`) would send a
     second event.
   - `:storage_failed` also produces one Sentry event. It carries the
     conversation id, the role and the changeset error keys. It is
     reported in exactly one place: `ConversationLoop.append/5`, which
     already writes the `:error` log line. `ask/4` does not report it
     again.
   - Client and loop reasons get no Sentry event from `ask/4` or the loop:
     `:no_credits`, `:rate_limited`, `:unavailable`, `:timeout`,
     `:disabled`, `:max_iterations`, `:not_found`, `:empty_message`.
     `AnthropicClient` already reports `:auth`, `:invalid_request` and
     `:unexpected` itself, and those are not reported a second time.
3. **`mix cash_lens.assistant.ask [--user <email>] "<question>"`.** The task
   - runs `app.start`;
   - resolves the user with `Ownership.operator_parse_args/1` and
     `Ownership.operator_user!/1`, like `cash_lens.recompute_competencia`;
   - joins the remaining arguments with spaces to form the question, and a
     missing or blank question gives `Mix.raise` with the usage;
   - calls `Assistant.start_conversation/1`, then `Assistant.ask/4` with no
     screen context.

   On `{:ok, message}` it prints the `"text"` of each text block of the
   message, in order, through `Mix.shell().info/1`. A truncated reply ends
   with its notice, which is already one of those blocks. On
   `{:error, reason}` it calls `Mix.raise` with a message naming the reason.
   For `:disabled` the message also says to set `ANTHROPIC_API_KEY`. Each
   run is a new saved conversation.
4. **Configuration and registry docs.**
   - `.env.example` gains commented `# ANTHROPIC_API_KEY=` and
     `# ANTHROPIC_MODEL=` lines. A short comment says three things: the key
     is optional (without it the assistant is disabled), the model defaults
     to `claude-opus-5-5`, and the same lines go in `dev.env` for the
     compose stack.
   - `docs/behavior.md` gains a `## Financial assistant` area with the three
     lines under Behavior changes.
   - `AGENTS.md` gains a bullet for the new mix task next to the
     `mix cash_lens.import` bullet (around line 177), and `assistant.ask` is
     added to the `lib/mix/tasks/` file-map entry (around line 269).

Not covered: the panel, the user-facing error text, async `ask/4` and the
`/privacy` notice (CL-72); `screen_context` building (CL-73); any change to
the client's retry or classification, the tool catalogue, the schema or the
system prompt (CL-74..CL-77); streaming and token or cost accounting.

## Approach

Files touched:

- `lib/cash_lens/assistant.ex`: `ask/4` rescues exceptions and logs and
  reports them as in Scope 2. The `@doc` already promises "Never raises".
- `lib/cash_lens/assistant/conversation_loop.ex`: `append/5` adds the
  `:storage_failed` Sentry event next to its existing `Logger.error`.
- `lib/mix/tasks/cash_lens.assistant.ask.ex`: new
  `Mix.Tasks.CashLens.Assistant.Ask`, with a `@shortdoc` and a moduledoc
  giving the usage.
- `.env.example`, `docs/behavior.md`, `AGENTS.md`: as in Scope 4.
- `test/cash_lens/assistant/end_to_end_test.exs`: new test module. It is
  `DataCase` and `async: false`. In setup it
  - sets `:assistant_client` to `AnthropicClient`;
  - puts a fake `:api_key` and a no-op `:sleep` in the `AnthropicClient`
    config;
  - deletes `:model` from that config, so the client's `@defaults` model
    applies even when the shell exports `ANTHROPIC_MODEL`
    (`config/runtime.exs` writes `:model` in every environment);
  - restores all of these in `on_exit`.

  A `Req.Test.stub` serves scripted responses in order and sends each
  request's headers and decoded JSON body to the test process. Sentry
  events are captured with `Sentry.Test`.
- `test/cash_lens/assistant/ask_test.exs`: new cases, using `ClientMock` and
  `Sentry.Test`.
- `test/mix/tasks/cash_lens_assistant_ask_test.exs`: new test module. It is
  `DataCase` and `async: false`, and uses `ClientMock` and
  `ExUnit.CaptureIO`.

Test criteria (exact test names):

- `end_to_end_test.exs`:
  - `"ask/4 runs a tool round trip over the Anthropic client"`. The stub
    answers `tool_use` for `list_accounts`, then `end_turn` text. Expect:
    - exactly two HTTP requests;
    - the second request's last message is a `user` turn holding a
      `tool_result` for that `tool_use_id`, and its decoded content names
      the fixture account;
    - `{:ok, %Message{role: "assistant"}}` is returned;
    - four messages are saved.
  - `"the wire request carries the headers, model and cache_control"`. The
    first request carries:
    - `x-api-key` equal to the fake key and `anthropic-version: 2023-06-01`;
    - `model` equal to `"claude-opus-5-5"`;
    - a system text equal to the contents of
      `docs/tasks/assistant-system-prompt.md`;
    - `cache_control` on the system block and on the last tool only.
  - `"an insufficient-credit 400 through ask/4 returns :no_credits once and
    reports nothing"`. The stub returns `400 invalid_request_error` with
    "Your credit balance is too low…". Expect one request,
    `{:error, :no_credits}`, only the user message saved, and no Sentry
    events.
  - `"a 529 mid-loop through ask/4 returns :unavailable and keeps the saved
    messages"`. The stub returns `tool_use`, then 529 on every later
    request. Expect:
    - `2 + max_unavailable_retries` requests;
    - `{:error, :unavailable}`;
    - the user, assistant and tool_result messages still saved;
    - after the stub is switched to `end_turn`, a following `ask/4` in the
      same conversation returns `{:ok, _}`.
- `ask_test.exs`:
  - `"an exception inside the loop returns :unexpected and reports it
    without content"`. `ClientMock.create_message` raises a `RuntimeError`
    whose message holds a sentinel string. Expect:
    - `ask/4` returns `{:error, :unexpected}` and does not raise;
    - the user message is still saved;
    - exactly one Sentry event, naming `RuntimeError` and the conversation
      id;
    - the sentinel appears neither in the event (inspected as a whole) nor
      in the captured log.
  - `"storage_failed is reported to Sentry"`. Reuse the existing
    empty-content reply. Expect exactly one Sentry event carrying the
    conversation id and no message content.
  - `"client reasons produce no Sentry event from ask/4"`. One case per
    reason in Scope 2's last bullet: client reasons come from the mock,
    `:max_iterations` from a low `max_iterations`, and `:disabled`,
    `:not_found` and `:empty_message` from their existing set-ups. Each
    leaves no Sentry events.
- `cash_lens_assistant_ask_test.exs`:
  - `"prints the assistant's answer"`. The mock returns two text blocks,
    and both appear in order in the captured output.
  - `"raises naming the reason when the assistant is disabled"`. With
    `enabled?` false, the task raises `Mix.Error` and the message contains
    `disabled` and `ANTHROPIC_API_KEY`.
  - `"raises naming the reason on a client error"`, for example
    `:no_credits`.
  - `"uses the user given by --user"`. With two users, the new conversation
    belongs to the named user, and the other user has none.
  - `"raises the usage without a question"`.
- `node scripts/behavior.js area "Financial assistant"` prints the three
  lines.
- `grep ANTHROPIC .env.example` is non-empty.
- `mix precommit` passes (format, `credo --strict`, full suite).

## Behavior changes

- added: Financial assistant — `mix cash_lens.assistant.ask` asks the read-only financial assistant a question from the command line and prints its answer. (`test/mix/tasks/cash_lens_assistant_ask_test.exs`) (CL-81)
- added: Financial assistant — Without `ANTHROPIC_API_KEY` the assistant is disabled: nothing is sent to Anthropic and nothing is saved. (`test/cash_lens/assistant/ask_test.exs`) (CL-81)
- added: Financial assistant — A failed question returns a typed error and never crashes; only unexpected failures are reported to Sentry. (`test/cash_lens/assistant/end_to_end_test.exs`) (CL-81)

These are the three lines from CL-71's spec. Each is added to `docs/behavior.md`
without the trailing task id, in the registry's existing
`- <text> (<path>)` format.

## Expected Results

- [ ] `ask/4` completes a tool_use → tool_result → final-answer round trip through `AnthropicClient` against a `Req.Test` stub, in the passing test "ask/4 runs a tool round trip over the Anthropic client" in `test/cash_lens/assistant/end_to_end_test.exs`.
- [ ] The wire request carries the `x-api-key` and `anthropic-version` headers, the default model `claude-opus-5-5`, and `cache_control` on the system block and last tool only, in the passing test "the wire request carries the headers, model and cache_control".
- [ ] An insufficient-credit 400 makes `ask/4` return `{:error, :no_credits}` after one request with no Sentry event, in the passing test "an insufficient-credit 400 through ask/4 returns :no_credits once and reports nothing".
- [ ] A 529 after a tool round makes `ask/4` return `{:error, :unavailable}` with the earlier messages still saved, in the passing test "a 529 mid-loop through ask/4 returns :unavailable and keeps the saved messages".
- [ ] An exception inside the loop makes `ask/4` return `{:error, :unexpected}` instead of raising, with one Sentry event and no exception message in logs or event, in the passing test "an exception inside the loop returns :unexpected and reports it without content" in `test/cash_lens/assistant/ask_test.exs`.
- [ ] `mix cash_lens.assistant.ask --user <email> "<question>"` prints the answer text and raises naming the reason (and `ANTHROPIC_API_KEY` when disabled), in the passing tests of `test/mix/tasks/cash_lens_assistant_ask_test.exs`, including "prints the assistant's answer".
- [ ] `grep ANTHROPIC .env.example` prints commented `ANTHROPIC_API_KEY=` and `ANTHROPIC_MODEL=` lines.
- [ ] `node scripts/behavior.js area "Financial assistant"` prints the three lines listed under Behavior changes.

## Operator Results Coverage

The task's results were written by the pipeline when CL-71 was sent back
(`operator_expected_results` is empty). Each one is kept in meaning:

| Task result | Covered by | Returned result |
|---|---|---|
| 1 Round trip | Scope 1; test criteria, end_to_end | 1 |
| 2 Wire headers, model, cache_control | Scope 1; end_to_end | 2 |
| 3 Insufficient credit | Scope 1; end_to_end | 3 |
| 4 529 mid-loop | Scope 1; end_to_end | 4 |
| 5 Exception → :unexpected | Scope 2; ask_test | 5 |
| 6 Mix task | Scope 3; mix task test | 6 |
| 7 `.env.example` | Scope 4 | 7 |
| 8 Behavior registry area | Scope 4; Behavior changes | 8 |

## Out of Scope

See "Not covered" above. There are no UI changes, so there is no mock. CL-71's
manual check stays the operator's to run against the real API after merge:
with the real key in `.env`,
`mix cash_lens.assistant.ask --user <email> "Onde posso economizar este mês?"`
should print a Portuguese answer whose amounts match the Cash Lens screens. It
is not a gate for this task.
