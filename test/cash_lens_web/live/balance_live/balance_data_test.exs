defmodule CashLensWeb.BalanceLive.BalanceDataTest do
  use CashLens.DataCase, async: true

  import CashLens.AccountingFixtures
  import CashLens.AccountsFixtures

  alias CashLens.Users.User
  alias CashLensWeb.BalanceLive.BalanceData

  @today ~D[2026-10-25]
  @defaults %{"account_id" => "", "month" => "10", "year" => "2026"}
  @uuid "1b4e28ba-2fa1-11d2-883f-0016d3cca427"

  test "filters_from_params whitelists keys and values" do
    assert BalanceData.filters_from_params(%{}, @today) == @defaults

    # Present but empty means "all", unlike an absent key.
    assert BalanceData.filters_from_params(%{"year" => "", "month" => ""}, @today) ==
             %{"account_id" => "", "month" => "", "year" => ""}

    assert BalanceData.filters_from_params(
             %{"year" => "2024", "month" => "03", "account_id" => String.upcase(@uuid)},
             @today
           ) == %{"account_id" => @uuid, "month" => "3", "year" => "2024"}

    assert BalanceData.filters_from_params(%{"account_id" => ""}, @today) == @defaults

    for params <- [
          %{"year" => "26"},
          %{"year" => "20261"},
          %{"year" => "abcd"},
          %{"year" => "2026\n"},
          %{"year" => 2026},
          %{"year" => ["2026"]},
          %{"month" => "13"},
          %{"month" => "0"},
          %{"month" => "1.5"},
          %{"month" => "abc"},
          %{"month" => 3},
          %{"month" => %{"a" => "1"}},
          %{"account_id" => "x"},
          # 36 characters, but no UUID.
          %{"account_id" => String.duplicate("z", 36)},
          # 16 bytes: Ecto.UUID.cast/1 alone would read it as a raw UUID.
          %{"account_id" => "abcdefghijklmnop"},
          %{"account_id" => [@uuid]},
          %{"foo" => "bar", "page" => "2"}
        ] do
      assert BalanceData.filters_from_params(params, @today) == @defaults,
             "#{inspect(params)} should fall back to the defaults"
    end

    assert BalanceData.filters_from_params(nil, @today) == @defaults
    assert BalanceData.filters_from_params("year=2024", @today) == @defaults
  end

  test "to_query round-trips through filters_from_params" do
    assert BalanceData.to_query(@defaults, @today) == []

    assert BalanceData.to_query(%{"account_id" => "", "month" => "", "year" => ""}, @today) ==
             [{"month", ""}, {"year", ""}]

    assert BalanceData.to_query(
             %{"account_id" => @uuid, "month" => "3", "year" => "2026"},
             @today
           ) == [{"account_id", @uuid}, {"month", "3"}]

    for params <- [
          %{},
          %{"year" => "", "month" => ""},
          %{"year" => "2024"},
          %{"month" => "7"},
          %{"month" => ""},
          %{"year" => ""},
          %{"account_id" => @uuid},
          %{"account_id" => @uuid, "month" => "", "year" => "2025"}
        ] do
      filters = BalanceData.filters_from_params(params, @today)
      query = BalanceData.to_query(filters, @today)

      assert BalanceData.filters_from_params(query, @today) == filters
      # The same through a real URL, as the screen reads it back.
      assert query
             |> URI.encode_query()
             |> URI.decode_query()
             |> BalanceData.filters_from_params(@today) ==
               filters

      assert Enum.map(query, &elem(&1, 0)) == Enum.sort(Enum.map(query, &elem(&1, 0)))
    end
  end

  test "load splits cash and card balances and totals each group", %{current_user_id: user_id} do
    user = Repo.get!(User, user_id)
    cash = account_fixture(%{name: "Conta Corrente"})
    card = account_fixture(%{name: "Cartão", is_credit_card: true})

    balance_fixture(%{
      account_id: cash.id,
      year: 2026,
      month: 10,
      initial_balance: "100.00",
      income: "50.00",
      expenses: "20.00",
      transfers_in: "10.00",
      transfers_out: "5.00",
      final_balance: "135.00"
    })

    balance_fixture(%{account_id: card.id, year: 2026, month: 10, final_balance: "-80.00"})
    balance_fixture(%{account_id: cash.id, year: 2026, month: 9})

    loaded = BalanceData.load(user, BalanceData.filters_from_params(%{}, @today))

    assert [%{account_id: cash_id}] = loaded.cash_balances
    assert cash_id == cash.id
    assert [%{account_id: card_id}] = loaded.card_balances
    assert card_id == card.id

    assert loaded.totals.cash == %{
             count: 1,
             initial_balance: Decimal.new("100.00"),
             income: Decimal.new("50.00"),
             expenses: Decimal.new("20.00"),
             transfers_in: Decimal.new("10.00"),
             transfers_out: Decimal.new("5.00"),
             final_balance: Decimal.new("135.00")
           }

    assert loaded.totals.cards.count == 1
    assert Decimal.equal?(loaded.totals.cards.final_balance, Decimal.new("-80.00"))

    everything = BalanceData.load(user, %{"account_id" => "", "month" => "", "year" => ""})
    assert length(everything.cash_balances) == 2
    assert everything.totals.cash.count == 2
  end
end
