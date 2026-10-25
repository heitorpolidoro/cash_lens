# CL-77 — Add assistant conversation loop and ask/4

Part of CL-71 (financial assistant core). Builds on CL-74 (API client,
`CashLens.Assistant.Client`), CL-75 (persistence, `CashLens.Assistant`
context) and CL-76 (read-only tools, `CashLens.Assistant.Tools`). CL-72 (panel)
consumes the public API defined here; CL-73 fills `screen_context`.

## Scope

The public entry points of `CashLens.Assistant` that turn one user question
into a persisted, answered exchange: build the request, run the tool-use loop
against the client, save every message as it happens, and return either the
final assistant message or a typed error. Nothing here raises toward the
caller.

Covered:

1. **`start_conversation(user)`** — `{:ok, conversation}` |
   `{:error, changeset}`; a thin wrapper over CL-75's
   `create_conversation(user, %{})`.
2. **`ask(user, conversation, text, screen_context \\ nil)`** —
   returns `{:ok, %CashLens.Assistant.Message{}}` (the final assistant message,
   already persisted) or `{:error, reason}`, where `reason` is one of:
   - every CL-74 client reason, passed through unchanged: `:disabled`,
     `:no_credits`, `:rate_limited`, `:unavailable`, `:auth`, `:timeout`,
     `:invalid_request`, `:unexpected`;
   - `:max_iterations` — the loop limit was reached (item 6);
   - `:not_found` — `conversation` is not the user's (checked with CL-75's
     `get_conversation/2`; nothing is saved, no request is sent);
   - `:empty_message` — `text` is blank after trimming (nothing saved, no
     request);
   - `:storage_failed` — an `append_message` returned `{:error, changeset}`
     (logged with the conversation id and changeset error keys, no content).

   A public `@type ask_error` lists exactly these atoms. When
   `Client.enabled?/0` is false, `ask/4` returns `{:error, :disabled}` before
   saving the user message, so a disabled assistant leaves no unanswered rows.
3. **Screen context** — a non-blank string or non-empty map is added to the
   user message as a **second text block** whose text is
   `<tela_atual>\n…\n</tela_atual>` (a map is rendered with
   `Jason.encode!(map, pretty: true)`); the user's own text stays the first
   block, unchanged, so CL-72 can show it without the context. `nil`, `""`,
   whitespace and `%{}` add no block. The block is persisted with the message,
   so later turns keep the context the question was asked in.
4. **Request construction** (a new `CashLens.Assistant.Prompt` module):
   - `system` is a one-element list of text blocks holding the approved
     prompt from `docs/tasks/assistant-system-prompt.md`, embedded at compile
     time (`@external_resource` + `File.read!`) so the running app does not
     depend on `docs/` being present, with
     `"cache_control" => %{"type" => "ephemeral"}` on that block.
   - `tools` is `Tools.definitions/0` with the same `cache_control` added to
     the **last** definition only (caches the whole tool list).
   - `messages` is the conversation's full history from CL-75's
     `list_messages/2`, mapped to `%{"role", "content"}`, with **consecutive
     same-role messages merged** (their content lists concatenated, in order)
     so a history left ending on a user turn by an earlier error or limit
     stays a valid request.
   - `max_tokens` comes from config; `model` is left to the client (CL-74
     fills it).
   - The file `docs/tasks/assistant-system-prompt.md` is not on this branch
     today (it exists only in the main checkout). This task commits it,
     content copied verbatim from the main checkout's approved file — no
     wording changes.
5. **The loop** — after saving the user message, repeat:
   1. call `Client.create_message(params, [])`;
   2. on `{:error, reason}` → return `{:error, reason}`; everything saved so
      far stays saved;
   3. on `{:ok, body}` → save the assistant message with `body["content"]`
      unchanged and `stop_reason` = `body["stop_reason"]`;
   4. if `stop_reason` is `"tool_use"` → run `Tools.execute(user, name, input)`
      for every `tool_use` block in order, save **one** `"user"` message whose
      content is one `tool_result` block per call (`tool_use_id` from the
      block, `content` = `Jason.encode!` of the result map, `"is_error" => true`
      for `{:error, _}` results), then go to step 1 with the refreshed
      history;
   5. if `stop_reason` is `"max_tokens"` → item 7;
   6. any other `stop_reason` (`"end_turn"`, `"stop_sequence"`, `"refusal"`,
      unknown) → return `{:ok, assistant_message}`.

   Tool results are always saved before the next request, so no saved
   `tool_use` is ever left without its `tool_result`.
6. **Iteration limit** — `max_iterations` (config, default `8`) caps the
   number of `create_message` calls per `ask/4`. When a `tool_use` response
   arrives on the last allowed call, its tools still run and their results
   are saved (keeping the history valid), and `ask/4` returns
   `{:error, :max_iterations}` without a further request. One `:warning` log
   line with the conversation id and the limit; no content.
7. **Truncated reply** — a `"max_tokens"` response is final: no tools are
   run. The saved assistant message keeps `stop_reason: "max_tokens"`, drops
   any `tool_use` blocks (they may be cut off and would have no result), keeps
   the text blocks, and ends with one extra text block holding the Portuguese
   notice `"(Resposta incompleta: o limite de tamanho foi atingido. Peça para
   eu continuar.)"`. `ask/4` returns `{:ok, message}`, and the public
   `incomplete?(message)` is `true` for it (`stop_reason == "max_tokens"`),
   `false` otherwise.
8. **Config** — `config :cash_lens, CashLens.Assistant, max_iterations: 8,
   max_tokens: 4096` in `config/config.exs`; tests may override with
   `Application.put_env` restored in `on_exit`.

Not covered (other tasks):

- HTTP, retries, error classification, logging/Sentry of API failures — CL-74
  (this task passes its reasons through and adds no Sentry reports).
- Tables, schemas, ownership, LGPD — CL-75; tool catalogue and executors —
  CL-76; the panel, Portuguese error texts for each reason, async execution
  of `ask/4` — CL-72; building the `screen_context` content — CL-73.
- Streaming, conversation titles, token accounting, editing or deleting
  messages, changing the system prompt's wording.

## Approach

Files touched:

- `lib/cash_lens/assistant.ex` — add `start_conversation/1`, `ask/4`,
  `incomplete?/1` and the `ask_error` type; `ask/4` delegates the loop.
- `lib/cash_lens/assistant/conversation_loop.ex` — new: the loop, iteration
  limit, tool-result building and truncation handling (items 5–7).
- `lib/cash_lens/assistant/prompt.ex` — new: embedded system prompt,
  `cache_control` placement, history mapping and same-role merging, screen
  context block (items 3–4).
- `docs/tasks/assistant-system-prompt.md` — added to the branch, verbatim.
- `config/config.exs` — `CashLens.Assistant` `max_iterations` / `max_tokens`.
- `test/cash_lens/assistant/ask_test.exs` — new, see below.
- `AGENTS.md` — file-map lines for `conversation_loop.ex` and `prompt.ex`.

Test criteria (`CashLens.Assistant.AskTest`, `DataCase`, Mox
`CashLens.Assistant.ClientMock` from CL-74 with `verify_on_exit!`; every
`expect` callback captures the params it receives so tests can assert on the
request; real CL-76 tools over fixture data):

- `"start_conversation and ask return the final assistant message"` — one
  `end_turn` response; `{:ok, %Message{role: "assistant"}}`; the conversation
  holds the user and assistant messages in order.
- `"screen_context is sent as a tela_atual block and nil adds none"` — string
  and map cases produce a second text block wrapped in
  `<tela_atual>`…`</tela_atual>`; `nil` and `""` produce a single block.
- `"system prompt and tools are sent with cache_control"` — `system` text
  equals the file's content; the system block and only the last tool carry
  `cache_control`; tool names equal `Tools.definitions/0`'s.
- `"tool_use runs the tool and sends tool_result until the final answer"` —
  first response `tool_use` for `list_accounts`, second `end_turn`; the second
  request ends with a user message holding a `tool_result` for that
  `tool_use_id` whose content decodes to the fixture account; four messages
  saved.
- `"invalid tool input is returned to the model as an is_error tool_result"`.
- `"stops at max_iterations and returns an error without raising"` — limit 2,
  mock always answers `tool_use`; exactly 2 calls; `{:error, :max_iterations}`;
  the last saved message is the tool_result.
- `"max_tokens saves an incomplete reply with a notice"` — `incomplete?/1` is
  true; last block is the notice; a `tool_use` block in the truncated response
  is not saved and no tool runs.
- `"an error mid-loop keeps the messages already saved"` — `tool_use` then
  `{:error, :unavailable}`; returns the error; user, assistant and tool_result
  messages remain; a following `ask/4` sends a valid request (consecutive user
  messages merged).
- `"client errors are returned as typed errors"` — one case per
  `:no_credits`, `:rate_limited`, `:unavailable`, `:auth`, `:timeout`,
  `:disabled` returned by the mock; each yields `{:error, reason}`, no raise.
- `"disabled assistant saves nothing"` — `enabled?` stubbed false; no
  `create_message` call; no message rows.
- `"another user's conversation returns :not_found"` and
  `"blank text returns :empty_message"` — no request, nothing saved.

`mix test`, `mix credo --strict` and `mix format --check-formatted` pass.

## Behavior changes

none — `ask/4` is reachable only from code until CL-72 adds the panel, which
adds the assistant's registry lines. Existing lines on ownership/RLS are
relied on, not changed.

## Expected Results

- [ ] `start_conversation/1` and `ask/4` return `{:ok, assistant_message}` on a stubbed final answer, in the passing test `"start_conversation and ask return the final assistant message"`.
- [ ] A non-blank `screen_context` is sent as a `<tela_atual>` text block and `nil` adds none, in the passing test `"screen_context is sent as a tela_atual block and nil adds none"`.
- [ ] The request's system text equals `docs/tasks/assistant-system-prompt.md` and both the system block and the last tool carry `cache_control`, in the passing test `"system prompt and tools are sent with cache_control"`.
- [ ] A `tool_use` response is executed and answered with a `tool_result` until the final answer, in the passing test `"tool_use runs the tool and sends tool_result until the final answer"`.
- [ ] The loop stops at the configured limit and returns `{:error, :max_iterations}` without raising, in the passing test `"stops at max_iterations and returns an error without raising"`.
- [ ] A `max_tokens` response is saved with `stop_reason: "max_tokens"` and a trailing notice block, and `incomplete?/1` is true, in the passing test `"max_tokens saves an incomplete reply with a notice"`.
- [ ] An error mid-loop keeps the user, assistant and tool messages already saved, in the passing test `"an error mid-loop keeps the messages already saved"`.
- [ ] `:no_credits`, `:rate_limited`, `:unavailable`, `:auth`, `:timeout` and `:disabled` from the client are each returned by `ask/4` as `{:error, reason}`, in the passing test `"client errors are returned as typed errors"`.

## Operator Results Coverage

The task arrived with eight results from the CL-71 split (none from the
operator directly); each is kept in meaning, reworded to name its test.

| Original result | Spec section | Returned result |
|---|---|---|
| `start_conversation/1` and `ask/4` exist; `{:ok, msg}` on stubbed answer | Scope 1–2 | 1 |
| `screen_context` → `<tela_atual>` block, nil adds none | Scope 3 | 2 |
| System prompt from the approved file; system and tools cached | Scope 4 | 3 |
| `tool_use` → execute → `tool_result` until final; two-step Mox test | Scope 5 | 4 |
| Iteration limit → typed error, no raise | Scope 6 | 5 |
| `max_tokens` → saved reply flagged incomplete with notice | Scope 7 | 6 |
| Incremental persistence survives a mid-loop error | Scope 5 | 7 |
| Six client errors returned as `{:error, type}`, Mox-covered | Scope 2 | 8 |

## Out of Scope

See "Not covered" above. No UI, so no mock.
