# CL-83 — Render assistant replies as formatted Markdown in the chat panel

Mockup: [`docs/tasks/CL-83-mock.html`](CL-83-mock.html) — before/after toggle, a wide table, and the sanitized hostile reply.

## Scope

The financial assistant's replies are Markdown, but `CashLensWeb.AssistantPanelLive`
prints every message as escaped plain text (`<p class="whitespace-pre-wrap">{item.text}</p>`),
so the operator sees literal `**`, `## ` and `- ` markers and pipe-drawn tables.
This task renders **assistant** messages as sanitized HTML inside the existing
chat bubble. The text comes from the model and can echo user data (transaction
descriptions, category names, screen context), so it is treated as untrusted.

Covered:

- A server-side Markdown renderer for assistant text: CommonMark plus GFM tables,
  strikethrough and autolinks; headings, bold/italic, ordered and bulleted lists,
  inline code, fenced code blocks, block quotes, tables, links.
- Sanitization of the rendered HTML, whatever the input: raw HTML in the Markdown
  is escaped or removed, no `script`/`style`/`iframe`/`img` element, no `on*`
  attribute, no `style` attribute, and link `href`s limited to `http`, `https`
  and `mailto` (a `javascript:` or `data:` link loses its `href`). Images are
  stripped because an image URL the model writes would be fetched by the browser
  — a channel for leaking the user's data to a third-party host.
- Every rendered link opens in a new tab: `target="_blank"` and
  `rel="noopener noreferrer"`.
- A single newline inside a paragraph renders as a line break (`<br>`), so replies
  keep the line structure they have today under `whitespace-pre-wrap`.
- One rendering path for both sources of assistant items: messages reloaded on
  `"restore"` and the reply loaded after an `{:assistant_reply, …}` broadcast
  (both already go through `load_items/2` → `to_item/1`).
- Scoped styling for the rendered elements inside the assistant bubble (sizes fit
  a 420px panel: headings no larger than `text-base`, list markers, table borders,
  code background), and a wrapper with `overflow-x-auto` so a wide table or code
  block scrolls inside the bubble instead of widening the panel.
- A rendering failure never crashes the panel: the item falls back to today's
  escaped plain text.

Not covered:

- **User messages** stay exactly as today: escaped plain text with
  `whitespace-pre-wrap`, never parsed as Markdown — including the optimistic item.
- Error notices, the "Resposta incompleta" badge, the thinking indicator and the
  empty state are unchanged.
- No syntax highlighting of code blocks, no copy-to-clipboard button, no
  streaming/incremental rendering, no change to the system prompt or to what is
  stored in `assistant_messages`.
- The CLI (`mix cash_lens.assistant.ask`) keeps printing raw Markdown.

## Approach

**Library.** Add **MDEx** (`{:mdex, "~> <current>"}`) to `mix.exs`: it parses
CommonMark/GFM (comrak) and has a built-in sanitizer (ammonia) configurable for
allowed tags, URL schemes, `link_rel` and fixed attribute values such as
`target="_blank"` on `a`. It ships precompiled NIFs, so no Rust toolchain is
needed locally or in the Dockerfile. Use the sanitizer, not hand-rolled regexes;
keep raw HTML in the source disabled (not `unsafe`) as a first line of defense.
If MDEx's precompiled binary is unavailable for the build target, Earmark +
HtmlSanitizeEx is the acceptable fallback, with the same behavior and tests.

**Files touched:**

- `mix.exs` / `mix.lock` — declare the Markdown dependency.
- `lib/cash_lens_web/assistant_markdown.ex` (new) — `CashLensWeb.AssistantMarkdown`,
  one public function turning assistant text into a `Phoenix.HTML.safe()` value:
  parse, render with hard line breaks, sanitize with the allow-list above, force
  link `target`/`rel`; on any error return the HTML-escaped text instead.
  `@moduledoc` states that its output is the only HTML the panel injects unescaped.
- `lib/cash_lens_web/live/assistant_panel_live.ex` — `to_item/1` for an assistant
  message also stores the rendered HTML on the item (computed once per load, not on
  every render); the template renders assistant items from that HTML inside a
  `<div class="assistant-markdown overflow-x-auto min-w-0 break-words">` and user
  items with the current `<p class="whitespace-pre-wrap break-words">`. Replace the
  "no Markdown" HEEx comment. If `mix security` (sobelow) flags the unescaped
  output, add a `sobelow_skip` with a one-line reason pointing at the sanitizer.
- `assets/css/app.css` — rules scoped under `.assistant-markdown` for `h1`–`h6`,
  `p` spacing, `ul`/`ol` markers and indentation, `code`/`pre` background and
  monospace, `table`/`th`/`td` borders and padding, `blockquote`, `a` colour and
  underline. Nothing outside that class changes.
- `test/cash_lens_web/assistant_markdown_test.exs` (new) — unit tests (below).
- `test/cash_lens_web/live/assistant_panel_live_test.exs` — new LiveView tests; the
  existing assertion on `"Setembro teve mais despesas.\nVeja abaixo."` (line 153)
  is updated to the `<br>` rendering if it no longer matches.
- `AGENTS.md` — file-map line for `assistant_markdown.ex`; `docs/behavior.md` — the
  registry line below.

**Test criteria.**

- Unit, formatting: one sample with `## Resumo`, `**Mercado**`, a `- ` list, inline
  `` `code` ``, a fenced block and a GFM table renders `h2`, `strong`, `ul`/`li`,
  `code`, `pre` and `table` elements (asserted by parsing the HTML with
  `LazyHTML`), and its visible text contains no `**`, no line starting with `## `
  and no line starting with `- `.
- Unit, sanitization: input holding `<script>alert(1)</script>`,
  `<img src=x onerror=alert(1)>`, `[x](javascript:alert(1))` and
  `![p](https://evil.example/p.png)` yields no `script` or `img` element, no
  attribute whose name starts with `on`, and no `href` starting with `javascript:`.
- Unit, links: `[site](https://example.com)` and an autolink render `a` elements
  with `target="_blank"` and `rel="noopener noreferrer"`.
- LiveView, user text: sending `**x**` shows the literal `**x**` in the user
  bubble (`[data-role=user]`) and no `strong` there.
- LiveView, both paths: a conversation with a stored Markdown assistant message,
  loaded through `"restore"`, shows a `strong`/`ul` inside
  `[data-role=assistant] .assistant-markdown`; a new question whose stubbed reply
  is Markdown shows the same after the reply arrives.
- LiveView, overflow: the assistant wrapper carries `overflow-x-auto`.
- `mix precommit` passes.

## Behavior changes

- added: Financial assistant — Assistant replies in the chat panel render as sanitized Markdown (headings, bold, lists, tables, code, links opening in a new tab, no images or scripts); user messages stay plain text. (`lib/cash_lens_web/assistant_markdown.ex`) (CL-83)

## Expected Results

- [ ] A unit test renders an assistant sample with a heading, bold, a bulleted list, inline code, a fenced code block and a table, and finds `h*`, `strong`, `ul`/`li`, `code`, `pre` and `table` elements.
- [ ] For that sample, the rendered text contains no `**`, no line starting with `## ` and no line starting with `- `.
- [ ] A unit test with `<script>alert(1)</script>`, an `onerror=` attribute, a `[x](javascript:alert(1))` link and a Markdown image finds no `script` or `img` element, no `on*` attribute and no `javascript:` href.
- [ ] A unit test asserts rendered links carry `target="_blank"` and `rel="noopener noreferrer"`.
- [ ] A LiveView test sending `**x**` as the user message finds the literal `**x**` and no `strong` element in the user bubble.
- [ ] A LiveView test finds formatted markup in an assistant message both after `"restore"` of a stored conversation and after a newly received reply.
- [ ] The assistant message wrapper in the rendered panel carries the `overflow-x-auto` class.
- [ ] `mix precommit` passes, with the new Markdown dependency declared in `mix.exs`.

## Operator Results Coverage

| Original result | Spec section | Returned result |
|---|---|---|
| Heading/bold/list/code/pre/table elements | Test criteria — Unit, formatting | 1 |
| No literal `**`, `## `, `- ` | Test criteria — Unit, formatting | 2 |
| No script, on*, javascript: href | Scope (sanitization); Test criteria — Unit, sanitization | 3 (extended with images) |
| Links `target="_blank"` + `rel="noopener noreferrer"` | Scope; Test criteria — Unit, links | 4 |
| User `**x**` stays literal | Scope — Not covered; Test criteria — LiveView, user text | 5 |
| Restored history and new replies share rendering | Scope; Test criteria — LiveView, both paths | 6 |
| `overflow-x-auto` on the wrapper | Approach — `assistant_panel_live.ex`; Test criteria — LiveView, overflow | 7 |
| `mix precommit` passes, dependency in mix.exs | Approach — `mix.exs` | 8 |

## Out of Scope

Syntax highlighting, copy buttons, rendering Markdown in user messages or in the
CLI, changes to the system prompt, and any change to how messages are stored.
