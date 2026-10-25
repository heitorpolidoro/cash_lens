# CL-72 — Financial assistant: global button and side chat panel

Consumes the public API of CL-71's core as specified in CL-77
(`CashLens.Assistant.start_conversation/1`, `ask/4`, `incomplete?/1`,
`@type ask_error`) and CL-75 (`get_conversation/2`, `list_messages/2`).
CL-73 later turns the screen location this panel sends into real context.

Mock: [`docs/tasks/CL-72-mock.html`](CL-72-mock.html).

## Scope

1. **Global entry point.** A new sticky LiveView, `CashLensWeb.AssistantPanelLive`,
   is rendered from `layouts/app.html.heex` with
   `live_render(..., id: "assistant-panel", sticky: true)` — with `@socket` on
   LiveView screens and `@conn` on controller renders (dashboard `/`,
   `/account`) — and **only** when the layout's assigns hold a
   `current_user`. It mounts with `on_mount {CashLensWeb.UserAuth,
   :require_enabled_user}`, so it acts for the logged-in user only. It owns
   both the floating button and the panel.
2. **Button.** A round floating button fixed to the bottom-right corner
   (`hero-sparkles`, `aria-label="Abrir assistente financeiro"`), above page
   content (`fixed bottom-5 right-5 z-30`: above the topbar's `z-20`, below the
   mobile nav drawer's `z-40`), visible on every screen using the app layout.
   Clicking it opens the panel. The open panel covers it at every width (the
   panel's right edge sits over the button's corner), so the panel's close
   button (`aria-label="Fechar assistente"`) is what closes it. Placement is
   the open question in the mock (section "Botão"); the spec picks the
   floating button.
3. **Panel.** Opens on the right over the page, without navigating or
   reloading it: `fixed inset-y-0 right-0 z-50` — above the topbar (`z-20`),
   the button (`z-30`) and the mobile nav drawer (`z-40`). `w-[420px]` full
   height on `sm:` and wider, full screen (`w-full`) below `sm`. **There is no
   backdrop at any width**: from `sm` up the page to the left of the panel
   stays visible, scrollable and clickable, and clicking it does not close the
   panel; below `sm` the panel covers the whole viewport, so no backdrop is
   needed. The mock's "Camadas" note states the same. Header:
   title "Assistente financeiro", a "Nova conversa" button and a close button.
   Body: the conversation history, scrolled to the newest message. Footer: a
   textarea (Enter sends, Shift+Enter breaks a line) and a send button.
4. **History rendering.** From `list_messages/2`:
   - a `"user"` message shows only its **first** text block (the
     `<tela_atual>` block CL-77 appends is never shown); a `"user"` message
     whose content is only `tool_result` blocks is not shown;
   - an `"assistant"` message shows its text blocks joined, as plain text with
     preserved line breaks (`whitespace-pre-wrap`; HEEx escaping, no raw HTML
     and no Markdown rendering); `tool_use` blocks are not shown; a message for
     which `incomplete?/1` is true also gets an amber "Resposta incompleta"
     badge.
   - empty conversation: a short welcome text with three example questions as
     buttons that fill the textarea (the texts in the mock).
5. **Sending without blocking the UI.** On submit the panel trims the text
   (blank → ignored), creates the conversation with `start_conversation/1` if
   there is none, appends the user bubble optimistically, sets a "pensando"
   state (animated dots bubble "Analisando seus dados…"), disables the send
   button (the textarea stays editable) and starts `ask/4` in a process under a
   new `CashLens.Assistant.TaskSupervisor` (`Task.Supervisor.start_child`, not
   linked to the LiveView). That process binds the user for row-level security
   (`Repo.with_user/2`), registers itself in a new
   `CashLens.Assistant.Registry` under the conversation id, and runs `ask/4`
   inside `try` with `rescue` for any exception and `catch` for `:exit` and
   `:throw`; a raise, exit or throw becomes `result = {:error, :unexpected}`
   (logged with `Logger.error`, never shown). In every case — success, error
   tuple or crash — the process then broadcasts
   `{:assistant_reply, conversation_id, result}` on
   `CashLens.PubSub` topic `"assistant:#{user_id}:#{conversation_id}"`. The
   panel subscribes to that topic for its current conversation, and on the
   message reloads the history and clears "pensando". **The broadcast is the
   only way a reply or a failure reaches the panel: the LiveView does not
   monitor or link to the task.** The task exits right after broadcasting, so
   its Registry entry is gone and a later `"restore"` shows no "pensando".
   A second submit while a
   reply is pending is ignored. Both children are added to
   `CashLens.Application`. No streaming (CL-74's client has none).
6. **Screen location.** Every submit carries `window.location.pathname +
   window.location.search`, filled in by the JS hook (the sticky LiveView gets
   no `handle_params` from the screen). The panel splits it into path and
   decoded query params and passes them to a new
   `CashLens.Assistant.screen_context(user, path, params)`, whose result is the
   `screen_context` argument of `ask/4`. In this task it returns
   `%{"path" => path, "params" => params}`; CL-73 replaces its body. A
   location that does not start with `/` or exceeds 2048 bytes yields `nil`.
7. **Continuity.**
   - Live navigation inside `live_session :default`: the sticky LiveView keeps
     running, so the panel, its open state, typed text and pending reply
     survive.
   - Full page loads (the sidebar uses plain `<a href>`, and `/` is a
     controller): the hook keeps the current conversation id and the open
     state in `localStorage` (`cashlens.assistant.conversation`,
     `cashlens.assistant.open`) and sends them on mount (`"restore"` event).
     The panel loads the conversation with `get_conversation/2` — an unknown
     or another user's id is discarded silently (`localStorage` key cleared via
     a pushed event) — and shows "pensando" if the Registry has a live process
     for it. A reply that finishes during the reload is in the reloaded
     history (`ask/4` persists it) or arrives through the subscription.
   - "Nova conversa" clears the panel and the stored id; the next submit
     creates a new conversation. It is disabled while a reply is pending.
8. **Errors.** Every `{:error, reason}` broadcast (including the
   `:unexpected` the task produces from a crash, item 5) shows an inline red
   notice under the last bubble,
   never a stacktrace; the history and textarea are kept. Texts (Portuguese,
   exact):

   | reason | text | "Tentar de novo" |
   |---|---|---|
   | `:no_credits` | Os créditos da API do Claude acabaram. Recarregue em console.anthropic.com, em Billing. | no |
   | `:rate_limited`, `:unavailable` | O assistente está ocupado, tente de novo em instantes. | yes |
   | `:timeout` | O assistente demorou demais para responder. Tente de novo. | yes |
   | `:auth` | Chave da API inválida ou ausente. Confira ANTHROPIC_API_KEY. | no |
   | `:max_iterations` | A análise ficou longa demais e foi interrompida. Tente reformular a pergunta. | yes |
   | `:disabled` | — (see below) | — |
   | anything else | Algo deu errado ao falar com o assistente. Tente de novo. | yes |

   "Tentar de novo" calls a new `CashLens.Assistant.retry(user, conversation)`
   (two arguments, no screen context: the user message being retried already
   holds its `<tela_atual>` block, and the request is the saved history
   unchanged), which re-runs the CL-77 loop on the saved history **without**
   saving another user message, and returns `ask/4`'s result shape; when the
   conversation's last message is not a `"user"` message it returns
   `{:error, :nothing_to_retry}` and sends no request. The retry runs the same
   async path as item 5 (supervisor, Registry, `try`, broadcast); the retry
   click carries no location.
9. **Disabled assistant.** When `CashLens.Assistant.Client.enabled?/0` is
   false at mount, the button still shows; the panel replaces the textarea with
   a grey notice "O assistente está desligado: defina ANTHROPIC_API_KEY no .env
   e reinicie o app." and sends nothing. A `:disabled` reply at send time shows
   the same notice.

Not covered: building screen context from the route (CL-73); streaming;
Markdown rendering of replies; listing, renaming or deleting past
conversations; the core loop, client and tools (CL-74/75/76/77); any change to
the system prompt.

## Approach

Files touched:

- `lib/cash_lens_web/live/assistant_panel_live.ex` — new sticky LiveView:
  mount, restore, submit, retry, new conversation, PubSub reply, error texts.
- `lib/cash_lens_web/components/layouts/app.html.heex` — render the panel when
  a `current_user` is assigned.
- `lib/cash_lens_web/components/layouts.ex` — helper choosing `@socket` or
  `@conn` for `live_render`.
- `lib/cash_lens/assistant.ex` — add `screen_context/3` and `retry/2`.
- `lib/cash_lens/assistant/conversation_loop.ex` — (CL-77's) entry point that
  runs the loop on existing history, used by `retry/2`.
- `lib/cash_lens/application.ex` — `Task.Supervisor` and `Registry` children.
- `assets/js/app.js` — `AssistantPanel` hook: location field at submit,
  `localStorage` restore/save, Enter-to-send, scroll to bottom on update.
- `test/cash_lens_web/live/assistant_panel_live_test.exs` — new.
- `test/cash_lens/assistant/retry_test.exs` — new (or added to CL-77's
  `ask_test.exs`).
- `AGENTS.md` — file-map lines for the panel and the new supervision children.

Test criteria (`ConnCase` + `Phoenix.LiveViewTest`, logged-in enabled user,
`CashLens.Assistant.ClientMock` reachable from the task process — Mox global
mode or `allow`, test module `async: false`):

- `"the assistant button is on the dashboard and on live screens"` — `GET /`
  and `live(conn, "/transactions")` both contain `#assistant-panel` and the
  button's aria-label; a logged-out `GET /privacy` does not.
- `"sending a message shows thinking and then the reply"` — submit with
  `location: "/months/2026/9?compare=1"`; "Analisando" renders immediately;
  after the stubbed `end_turn` reply the assistant text renders and the
  thinking bubble is gone; the request's last user message carries a
  `<tela_atual>` block containing `/months/2026/9` and `"compare"`.
- `"each typed error shows its message and keeps the conversation"` — one case
  per row of the table; the earlier bubbles and the textarea remain, and
  "Tentar de novo" is present exactly for the rows marked yes.
- `"retry re-runs without a duplicate user message"` — after `:unavailable`,
  clicking retry with a stubbed reply leaves one user message in
  `list_messages/2`; `retry/2` on a conversation ending in an assistant
  message returns `{:error, :nothing_to_retry}` without calling the client.
- `"a crashing reply shows the generic error and clears thinking"` — the
  `ClientMock` stub raises `RuntimeError`; the panel replaces "Analisando"
  with "Algo deu errado ao falar com o assistente. Tente de novo." and a
  "Tentar de novo" button, the LiveView process is still alive, and
  `Registry.lookup(CashLens.Assistant.Registry, conversation_id)` is `[]`
  afterwards, so a `"restore"` of that conversation renders no "Analisando".
- `"restore loads the stored conversation and ignores another user's"` — the
  `"restore"` event with the user's id shows its history; with another user's
  id shows the empty state.
- `"disabled assistant shows the notice and sends nothing"` — `enabled?`
  stubbed false: notice rendered, no textarea, no client call.
- `"new conversation clears the panel"` — after a reply, "Nova conversa"
  empties the history and the next submit creates a second conversation.
- `"tela_atual and tool messages are not shown"` — a history with a context
  block and a tool round shows only the user's text and the final answer.

`mix test`, `mix credo --strict` and `mix format --check-formatted` pass.

## Behavior changes

Registry has no assistant area yet; these go under a new `## Financial assistant` area.

- added: Financial assistant — Every logged-in screen shows a floating button that opens a side chat panel with the financial assistant, whose conversation survives navigation and reloads. (`lib/cash_lens_web/live/assistant_panel_live.ex`) (CL-72)
- added: Financial assistant — Assistant API failures appear in the panel as fixed Portuguese messages per error type, with a retry button for transient ones. (`lib/cash_lens_web/live/assistant_panel_live.ex`) (CL-72)

## Expected Results

- [ ] `GET /` and `/transactions` render `#assistant-panel` with the floating button for a logged-in user, and a logged-out `/privacy` does not, in the passing test "the assistant button is on the dashboard and on live screens".
- [ ] A submitted message shows "Analisando" at once and the stubbed reply afterwards, with the location sent inside `<tela_atual>`, in the passing test "sending a message shows thinking and then the reply".
- [ ] Each typed error renders its exact text from the Scope table, keeps the history and textarea, and offers "Tentar de novo" only where marked, and a raising client ends "Analisando" with the generic error, in the passing tests "each typed error shows its message and keeps the conversation" and "a crashing reply shows the generic error and clears thinking".
- [ ] Retrying after an error leaves a single user message, in the passing test "retry re-runs without a duplicate user message".- [ ] The `restore` event reloads the user's own conversation and ignores another user's id, in the passing test "restore loads the stored conversation and ignores another user's".
- [ ] With the client disabled the panel shows the ANTHROPIC_API_KEY notice and sends no request, in the passing test "disabled assistant shows the notice and sends nothing".
- [ ] `mix test`, `mix credo --strict` and `mix format --check-formatted` pass.
- [ ] [operator] With the real key, ask a question in the browser, follow a sidebar link mid-answer, and confirm the reply appears in the reopened panel and the layout works at phone width.
