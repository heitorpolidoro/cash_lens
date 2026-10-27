defmodule CashLens.TransactionsFixtures do
  @moduledoc """
  This module defines test helpers for creating
  entities via the `CashLens.Transactions` context.
  """

  alias CashLens.Tenancy
  alias CashLens.Transactions.Items

  @doc """
  Generate a transaction. Accepts `:user` to create it for an explicit owner.
  """
  def transaction_fixture(attrs \\ %{}) do
    {user, attrs} = Tenancy.pop_user(attrs)

    account_id =
      attrs[:account_id] || CashLens.AccountsFixtures.account_fixture(%{user: user}).id

    {:ok, transaction} =
      Tenancy.acting_as(user, fn ->
        attrs
        |> Enum.into(%{
          amount: "120.5",
          date: ~D[2026-02-23],
          description: "some description",
          account_id: account_id
        })
        |> then(&CashLens.Transactions.create_transaction(user, &1))
      end)

    transaction
  end

  @doc """
  Generate a transfer rule.
  """
  def transfer_rule_fixture(attrs \\ %{}) do
    {user, attrs} = Tenancy.pop_user(attrs)
    source_account = CashLens.AccountsFixtures.account_fixture(%{user: user})
    destination_account = CashLens.AccountsFixtures.account_fixture(%{user: user})
    unique_id = System.unique_integer([:positive])

    Tenancy.acting_as(user, fn ->
      {:ok, rule} =
        attrs
        |> Enum.into(%{
          label: "Rule #{unique_id}",
          description_patterns: ["pattern-#{unique_id}"],
          source_account_id: source_account.id,
          destination_account_id: destination_account.id
        })
        |> then(&CashLens.Transactions.create_transfer_rule(user, &1))

      CashLens.Transactions.get_transfer_rule!(user, rule.id)
    end)
  end

  @doc """
  Generate a bulk ignore pattern.
  """
  def insert_bulk_ignore_pattern(attrs \\ %{}) do
    unique_id = System.unique_integer([:positive])
    {user, attrs} = Tenancy.pop_user(attrs)

    {:ok, pattern} =
      Tenancy.acting_as(user, fn ->
        attrs
        |> Enum.into(%{
          pattern: "pattern-#{unique_id}"
        })
        |> then(&CashLens.Transactions.create_bulk_ignore_pattern(user, &1))
      end)

    pattern
  end

  @doc """
  Generate a transaction item. Accepts `:user` and `:transaction`.
  """
  def transaction_item_fixture(attrs \\ %{}) do
    {user, attrs} = Tenancy.pop_user(attrs)
    {tx_opt, attrs} = Map.pop(attrs, :transaction)

    transaction =
      tx_opt ||
        case attrs[:transaction_id] do
          nil ->
            transaction_fixture(%{user: user, amount: "-100.00"})

          id ->
            Tenancy.acting_as(user, fn -> CashLens.Transactions.get_transaction!(user, id) end)
        end

    {:ok, item} =
      Tenancy.acting_as(user, fn ->
        attrs
        |> Map.delete(:transaction_id)
        |> Enum.into(%{
          description: "some item",
          amount: "-25.00"
        })
        |> then(&Items.create_item(user, transaction, &1))
      end)

    item
  end
end
