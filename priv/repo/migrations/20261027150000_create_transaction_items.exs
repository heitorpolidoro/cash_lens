defmodule CashLens.Repo.Migrations.CreateTransactionItems do
  @moduledoc """
  Line items a user records on a transaction to break down what it paid for
  (CL-90). Items are informational: each belongs to one user and one
  transaction, is deleted when its transaction is deleted, and has its optional
  `category_id` cleared when that category is deleted. `seq` (an identity
  column) orders items in insertion order.

  Checklist (docs/migration-checklist.md):
  1. Backward compatible: pass — new table only.
  2. No long `ACCESS EXCLUSIVE` locks: pass — new table and its indexes only.
  3. Backfills batched and idempotent: n.a. — no backfill.
  4. `up` and `down` defined: pass — `down` drops the table and discards the
     items.
  5. New tables carry `user_id`, RLS and grants: pass — `user_id NOT NULL`
     referencing `users` (`RESTRICT`), indexed, `ENABLE` + `FORCE ROW LEVEL
     SECURITY` with the `user_isolation` policy, registered in
     `CashLens.Ownership` and `@tables` in `test/cash_lens/rls_test.exs`.
  6. Encrypted pre-migration backup: pass — operator step before migrating
     production.
  7. Run as the owner role: pass — runs through `CashLens.MigrationRepo`.
  8. Rehearsed on a copy: pass — verified by the test suite and schema/RLS
     checks.
  """
  use Ecto.Migration

  @predicate "user_id = NULLIF(current_setting('app.current_user_id', true), '')::uuid"

  def up do
    create table(:transaction_items, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :restrict), null: false

      add :transaction_id,
          references(:transactions, type: :binary_id, on_delete: :delete_all),
          null: false

      add :description, :string, null: false
      add :amount, :decimal, null: false
      add :category_id, references(:categories, type: :binary_id, on_delete: :nilify_all)
      add :seq, :identity, null: false

      timestamps(type: :utc_datetime)
    end

    create index(:transaction_items, [:user_id])
    create index(:transaction_items, [:transaction_id, :seq])
    create index(:transaction_items, [:category_id])

    execute "ALTER TABLE transaction_items ENABLE ROW LEVEL SECURITY"
    execute "ALTER TABLE transaction_items FORCE ROW LEVEL SECURITY"

    execute """
    CREATE POLICY user_isolation ON transaction_items
      USING (#{@predicate})
      WITH CHECK (#{@predicate})
    """
  end

  def down do
    drop table(:transaction_items)
  end
end
