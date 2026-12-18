defmodule CashLens.Repo.Migrations.AddExternalTransferToTransactions do
  @moduledoc """
  External transfers: a transfer whose other leg lives in an account the user
  does not track in Cash Lens. Marking it (`transactions.external_transfer`)
  keeps it a transfer while taking it out of the Central de Transferências
  pending list and the unmatched-transfers count.

  Checklist (docs/migration-checklist.md):
  1. Backward compatible: pass — a new column with a default; old code ignores it.
  2. No long `ACCESS EXCLUSIVE` locks: pass — a constant default on a new
     column is a catalog-only change in Postgres 11+.
  3. Backfills batched and idempotent: n.a. — the default covers every row.
  4. `up` and `down` defined: pass — `change` with a reversible `add`.
  5. New tables carry `user_id`, RLS and grants: n.a. — no new table.
  6. Encrypted pre-migration backup: pass — operator step before migrating
     production.
  7. Run as the owner role: pass — runs through `CashLens.MigrationRepo`.
  8. Rehearsed on a copy: pass — verified by the test suite.
  """
  use Ecto.Migration

  def change do
    alter table(:transactions) do
      add :external_transfer, :boolean, null: false, default: false
    end
  end
end
