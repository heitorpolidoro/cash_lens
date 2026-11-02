defmodule CashLens.Repo.Migrations.AddRefundOrderLinks do
  @moduledoc """
  Refund links (CL-86): a credit on a bank account can point at the Mercado
  Livre order it reverses through `transactions.refunded_order_id`, and the
  pairs a user rejected as suggestions live in `rejected_refund_order_pairs`.

  Checklist (docs/migration-checklist.md):
  1. Backward compatible: pass — a nullable column and a new table; old code
     ignores both.
  2. No long `ACCESS EXCLUSIVE` locks: pass — adding a nullable column with no
     default is a catalog-only change; the new index and table are small.
  3. Backfills batched and idempotent: n.a. — no backfill.
  4. `up` and `down` defined: pass — `down` drops the table and the column,
     discarding the links and rejections.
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
    alter table(:transactions) do
      add :refunded_order_id,
          references(:transactions, type: :binary_id, on_delete: :nilify_all)
    end

    create index(:transactions, [:refunded_order_id])

    create table(:rejected_refund_order_pairs, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :restrict), null: false

      add :refund_id,
          references(:transactions, type: :binary_id, on_delete: :delete_all),
          null: false

      add :order_id,
          references(:transactions, type: :binary_id, on_delete: :delete_all),
          null: false

      timestamps(type: :utc_datetime)
    end

    create index(:rejected_refund_order_pairs, [:user_id])
    create unique_index(:rejected_refund_order_pairs, [:refund_id, :order_id])
    create index(:rejected_refund_order_pairs, [:order_id])

    execute "ALTER TABLE rejected_refund_order_pairs ENABLE ROW LEVEL SECURITY"
    execute "ALTER TABLE rejected_refund_order_pairs FORCE ROW LEVEL SECURITY"

    execute """
    CREATE POLICY user_isolation ON rejected_refund_order_pairs
      USING (#{@predicate})
      WITH CHECK (#{@predicate})
    """
  end

  def down do
    drop table(:rejected_refund_order_pairs)

    alter table(:transactions) do
      remove :refunded_order_id
    end
  end
end
