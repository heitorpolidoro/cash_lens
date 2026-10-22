# CL-75 — Add assistant conversation and message persistence

Part of CL-71 (financial assistant core). Siblings: CL-74 (API client), CL-76
(read-only tools), CL-77 (conversation loop and `ask/4`, blocked by this task),
CL-72 (panel UI).

## Scope

Storage for assistant conversations and their messages, owned per user, with
the same isolation and LGPD coverage as every other domain table, plus a small
user-scoped context API that CL-77 builds `ask/4` on.

Covered:

1. **Two new tables**, one migration:
   - `assistant_conversations` — `id` (binary_id), `user_id` (NOT NULL, FK
     `users`, `ON DELETE RESTRICT`, indexed), `title` (nullable string),
     timestamps (`utc_datetime`).
   - `assistant_messages` — `id` (binary_id), `user_id` (same as above),
     `conversation_id` (NOT NULL, FK `assistant_conversations`,
     `ON DELETE CASCADE`, indexed together with `seq`), `role` (NOT NULL,
     `"user"` or `"assistant"` — Anthropic sends tool results in a `user`
     message, so no third role), `content` (NOT NULL `jsonb` holding the
     Anthropic content-block list — text, `tool_use`, `tool_result` blocks —
     stored and returned unchanged), `stop_reason` (nullable string; CL-77
     records `max_tokens` here to flag an incomplete reply), `seq` (a database
     `bigserial`/identity column, read back after insert, used only for
     ordering), timestamps.
   - Both tables: `ENABLE` + `FORCE ROW LEVEL SECURITY` and the
     `user_isolation` policy copied from
     `20261014120000_enable_row_level_security.exs`, exactly as
     `20261019150000_create_pending_import_rows.exs` does. `up` and `down`
     defined; the moduledoc records the `docs/migration-checklist.md` outcomes
     (new tables only: backward compatible, no long locks, no backfill).
2. **Schemas** `CashLens.Assistant.Conversation` and
   `CashLens.Assistant.Message`, each with `belongs_to :user`. `Message`
   validates `role` in the two values and a non-empty `content` list, and
   checks `conversation_id` with `Ownership.validate_owned/3`.
3. **Ownership and privacy registration** — both schemas added to
   `CashLens.Ownership.domain_schemas/0`, `Message` before `Conversation`
   (dependents first, the order `Privacy` deletes in), at the head of the
   list. `CashLens.Privacy` picks them up through `@domain_owned`, so export
   gains `assistant_conversations` and `assistant_messages` keys and
   `delete_account/2` removes both, with no change to `privacy.ex` itself.
4. **Context `CashLens.Assistant`** (`lib/cash_lens/assistant.ex`, new; CL-74
   only adds modules under `lib/cash_lens/assistant/`). User first, as every
   context:
   - `create_conversation(user, attrs \\ %{})` → `{:ok, conversation}` |
     `{:error, changeset}`; sets `user_id` from `user`.
   - `list_conversations(user)` → the user's conversations, most recently
     updated first.
   - `get_conversation(user, id)` → `{:ok, conversation}` |
     `{:error, :not_found}` (also for another user's id or a malformed id).
   - `append_message(user, conversation, attrs)` → `{:ok, message}` |
     `{:error, changeset}`; sets `user_id` and `conversation_id`, and bumps the
     conversation's `updated_at` in the same transaction. A conversation not
     owned by `user` yields `{:error, changeset}` with an error on
     `conversation_id` and inserts nothing.
   - `list_messages(user, conversation)` → that conversation's messages
     ordered by `seq` ascending (insertion order, stable even for inserts in
     the same second); `[]` when the conversation belongs to another user.
   - Every query goes through `Ownership.scope/2`, so
     `user_scoping_audit_test.exs` passes without touching its allow list.

Not covered (other tasks):

- `start_conversation/1`, `ask/4`, the tool loop, `screen_context`, system
  prompt and incomplete-reply notice — CL-77 (it uses this API and the
  `stop_reason` column).
- Tools — CL-76; API client — CL-74; panel and conversation list UI — CL-72.
- Renaming, deleting or archiving a single conversation, retention limits,
  token accounting.

## Approach

Files touched:

- `priv/repo/migrations/<timestamp>_create_assistant_conversations_and_messages.exs`
  — new: both tables, indexes, RLS and policy (item 1).
- `lib/cash_lens/assistant/conversation.ex`, `lib/cash_lens/assistant/message.ex`
  — new schemas and changesets (item 2).
- `lib/cash_lens/assistant.ex` — new context (item 4).
- `lib/cash_lens/ownership.ex` — two entries in `@domain_schemas` (item 3).
- `test/cash_lens/rls_test.exs` — add both tables to `@tables` and seed one
  row of each per user in `seed/1`.
- `test/cash_lens/user_ownership_test.exs` — add both tables to
  `@tables_and_schemas`; the domain-schema count becomes 15.
- `test/cash_lens/privacy_test.exs` — domain-data setup also creates a
  conversation with a message for each user.
- `test/cash_lens/assistant_test.exs` — new, see below.
- `AGENTS.md` — file-map line for `assistant.ex` / `assistant/`.

Test criteria:

- `RlsTest` — the generated isolation tests for `assistant_conversations` and
  `assistant_messages` pass, the "RLS enabled and forced with one policy" and
  "every table with a user_id column is covered" tests pass. Add one test
  `"assistant_messages: a user cannot insert a message for another user"` that
  asserts the row-level-security `Postgrex.Error`.
- `UserOwnershipTest` — `user_id` NOT NULL, FK to `users` with RESTRICT,
  indexed, and `belongs_to :user`, for both tables; `domain_schemas` has 15
  entries.
- `PrivacyTest` — `"export includes the user's assistant conversations and
  messages only"` (own ids present, the other user's absent, `content`
  exported) and `"delete_account removes assistant conversations and
  messages"` (none left for the user, the other user's remain); the existing
  `"registry includes every domain schema"` still passes.
- `CashLens.AssistantTest`:
  - `"create_conversation and list_conversations are scoped to the user"`.
  - `"append_message stores content blocks unchanged and list_messages returns
    them in insertion order"` — at least three messages appended in the same
    second, including a `tool_use` and a `tool_result` block; order and
    content round-trip exactly.
  - `"append_message bumps the conversation's updated_at"`.
  - `"list_messages for another user's conversation returns []"`.
  - `"append_message to another user's conversation is rejected and inserts
    nothing"`.
  - `"get_conversation returns :not_found for another user's or a malformed
    id"`.
  - `"append_message rejects an unknown role and empty content"`.
- `mix ecto.migrate` and `mix ecto.rollback` (one step) run cleanly against
  the dev database; `mix test`, `mix credo --strict` and
  `mix format --check-formatted` pass.

## Behavior changes

none — the existing lines "Every domain table is owned by a user and queries
are filtered through `Ownership.scope/2`", "RLS isolates each user's rows" and
"A user can download an export of all their rows as JSON" already cover the
new tables; nothing user-visible appears until CL-72/CL-77, which add the
assistant's registry lines.

## Expected Results

- [ ] A migration creates `assistant_conversations` and `assistant_messages`, each with a NOT NULL `user_id` FK to `users`, and `mix ecto.migrate` followed by a one-step `mix ecto.rollback` runs cleanly.
- [ ] `test/cash_lens/rls_test.exs` lists both tables and passes, including a test that user A cannot read B's rows nor insert a message for B.
- [ ] Both schemas are in `CashLens.Ownership.domain_schemas/0` (15 entries) and `user_ownership_test.exs` passes for both tables.
- [ ] `Privacy.export/1` includes the user's `assistant_conversations` and `assistant_messages` and `Privacy.delete_account/2` removes them, in named `privacy_test.exs` tests that pass.
- [ ] `CashLens.AssistantTest` passes, showing `create_conversation`/`list_conversations` are user-scoped and `list_messages` returns appended messages in insertion order with content blocks unchanged.
- [ ] `list_messages` for another user's conversation returns `[]` and `append_message` to it returns `{:error, changeset}` inserting nothing, in named tests that pass.
- [ ] `mix test`, `mix credo --strict` and `mix format --check-formatted` pass.

## Operator Results Coverage

The task arrived with six results (from the CL-71 split, not the operator);
each is kept in meaning.

| Original result | Spec section | Returned result |
|---|---|---|
| Migration creates both tables with non-null `user_id`, migrate runs cleanly | Scope 1 | 1 |
| RLS like other tables; A cannot read/write B | Scope 1, Test criteria | 2 |
| Registered in `domain_schemas`, ownership coverage test passes | Scope 3 | 3 |
| Privacy export includes / delete removes them | Scope 3 | 4 |
| Context API, messages ordered by insertion | Scope 4 | 5 |
| `list_messages` for another user's conversation returns no rows or an error | Scope 4 (picks `[]`) | 6 |

## Out of Scope

See "Not covered" above. No UI, so no mock.
