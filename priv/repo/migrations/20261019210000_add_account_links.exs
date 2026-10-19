defmodule CashLens.Repo.Migrations.AddAccountLinks do
  use Ecto.Migration

  def change do
    alter table(:accounts) do
      add :linked_to_account_id, references(:accounts, type: :binary_id, on_delete: :nilify_all)
      add :group_name, :string
    end

    create index(:accounts, [:linked_to_account_id])
  end
end
