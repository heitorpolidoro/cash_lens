defmodule CashLens.Repo.Migrations.CreateAssistantConversationsAndMessages do
  @moduledoc """
  Storage for the financial assistant (CL-75): one row per conversation and one
  per message, each owned by a user. `assistant_messages.content` holds the
  Anthropic content-block list (text, `tool_use`, `tool_result`) unchanged, and
  `seq` (an identity column) orders messages in insertion order.

  Checklist (docs/migration-checklist.md): new tables only, so backward
  compatible and no long locks; no backfill; `up`/`down` defined (`down` drops
  both tables and discards the conversations); `user_id`, index, RLS and the
  `user_isolation` policy as for the other owned tables.
  """
  use Ecto.Migration

  @predicate "user_id = NULLIF(current_setting('app.current_user_id', true), '')::uuid"

  def up do
    create table(:assistant_conversations, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :restrict), null: false
      add :title, :string

      timestamps(type: :utc_datetime)
    end

    create index(:assistant_conversations, [:user_id])

    create table(:assistant_messages, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :restrict), null: false

      add :conversation_id,
          references(:assistant_conversations, type: :binary_id, on_delete: :delete_all),
          null: false

      add :role, :string, null: false
      add :content, :jsonb, null: false
      add :stop_reason, :string
      add :seq, :identity, null: false

      timestamps(type: :utc_datetime)
    end

    create index(:assistant_messages, [:user_id])
    create index(:assistant_messages, [:conversation_id, :seq])

    create constraint(:assistant_messages, :assistant_messages_role_check,
             check: "role IN ('user', 'assistant')"
           )

    for table <- ~w(assistant_conversations assistant_messages) do
      execute "ALTER TABLE #{table} ENABLE ROW LEVEL SECURITY"
      execute "ALTER TABLE #{table} FORCE ROW LEVEL SECURITY"

      execute """
      CREATE POLICY user_isolation ON #{table}
        USING (#{@predicate})
        WITH CHECK (#{@predicate})
      """
    end
  end

  def down do
    drop table(:assistant_messages)
    drop table(:assistant_conversations)
  end
end
