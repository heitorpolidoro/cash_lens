defmodule CashLens.Repo.Migrations.AddOrderLedger do
  use Ecto.Migration

  def change do
    alter table(:accounts) do
      add :is_order_ledger, :boolean, null: false, default: false
    end

    alter table(:transactions) do
      add :external_id, :string
    end

    create unique_index(:transactions, [:account_id, :external_id],
             where: "external_id IS NOT NULL",
             name: :transactions_account_id_external_id_index
           )
  end
end
