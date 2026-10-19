defmodule CashLens.Repo.Migrations.CreatePendingImportRows do
  @moduledoc """
  Rows an import parked because their account, date and amount equal those of a
  transaction that already exists (CL-65). They wait for the user to decide:
  discard, replace the existing transaction, or keep as a separate charge.

  Checklist (docs/migration-checklist.md): new table only, so backward
  compatible and no long locks; no backfill; `up`/`down` defined (`down` drops
  the table and discards the pending rows); `user_id`, index, RLS and the
  `user_isolation` policy as for the other owned tables.
  """
  use Ecto.Migration

  @predicate "user_id = NULLIF(current_setting('app.current_user_id', true), '')::uuid"

  def up do
    create table(:pending_import_rows, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :restrict), null: false

      add :account_id, references(:accounts, type: :binary_id, on_delete: :delete_all),
        null: false

      add :matched_transaction_id,
          references(:transactions, type: :binary_id, on_delete: :nilify_all)

      add :statement_id,
          references(:credit_card_statements, type: :binary_id, on_delete: :nilify_all)

      add :date, :date, null: false
      add :time, :time
      add :description, :string, null: false
      add :amount, :decimal, null: false
      add :fingerprint, :string, null: false
      add :dedup_key, :string
      add :source, :string
      add :source_file, :string
      add :category_id, references(:categories, type: :binary_id, on_delete: :nilify_all)

      timestamps(type: :utc_datetime)
    end

    create index(:pending_import_rows, [:user_id])
    create index(:pending_import_rows, [:matched_transaction_id])
    create unique_index(:pending_import_rows, [:user_id, :fingerprint])

    execute "ALTER TABLE pending_import_rows ENABLE ROW LEVEL SECURITY"
    execute "ALTER TABLE pending_import_rows FORCE ROW LEVEL SECURITY"

    execute """
    CREATE POLICY user_isolation ON pending_import_rows
      USING (#{@predicate})
      WITH CHECK (#{@predicate})
    """
  end

  def down do
    drop table(:pending_import_rows)
  end
end
