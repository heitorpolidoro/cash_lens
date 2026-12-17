defmodule CashLens.Repo.Migrations.AddAccountCurrencyAndExchangeRates do
  @moduledoc """
  Adds `currency` (default `"BRL"`, NOT NULL) to `accounts` and creates the
  user-scoped `exchange_rates` table with forced row-level security (CL-112).

  Reversible: `down/0` drops the RLS policy, the `exchange_rates` table and the
  `accounts.currency` column.
  """
  use Ecto.Migration

  @predicate "user_id = NULLIF(current_setting('app.current_user_id', true), '')::uuid"

  def up do
    alter table(:accounts) do
      add :currency, :string, size: 3, null: false, default: "BRL"
    end

    create table(:exchange_rates, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :restrict), null: false
      add :currency, :string, size: 3, null: false
      add :rate, :decimal, precision: 18, scale: 6, null: false
      add :quoted_on, :date, null: false
      add :fetched_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime)
    end

    create index(:exchange_rates, [:user_id])
    create unique_index(:exchange_rates, [:user_id, :currency])

    execute "ALTER TABLE exchange_rates ENABLE ROW LEVEL SECURITY"
    execute "ALTER TABLE exchange_rates FORCE ROW LEVEL SECURITY"

    execute """
    CREATE POLICY user_isolation ON exchange_rates
      USING (#{@predicate})
      WITH CHECK (#{@predicate})
    """
  end

  def down do
    execute "DROP POLICY user_isolation ON exchange_rates"
    execute "ALTER TABLE exchange_rates NO FORCE ROW LEVEL SECURITY"
    execute "ALTER TABLE exchange_rates DISABLE ROW LEVEL SECURITY"

    drop table(:exchange_rates)

    alter table(:accounts) do
      remove :currency
    end
  end
end
