defmodule CashLens.Repo.Migrations.WidenTransactionDescription do
  use Ecto.Migration

  # A Mercado Livre order lists every item it holds in its title: 77 of 589
  # scraped orders ran past varchar(255), up to 2261 characters (CL-84).
  # dedup_key embeds the normalized description, so it widens too.
  def change do
    alter table(:transactions) do
      modify :description, :text, from: :string
      modify :dedup_key, :text, from: :string
    end
  end
end
