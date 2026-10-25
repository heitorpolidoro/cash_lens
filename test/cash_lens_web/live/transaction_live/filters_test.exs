defmodule CashLensWeb.TransactionLive.FiltersTest do
  use ExUnit.Case, async: true

  alias CashLensWeb.TransactionLive.Filters
  alias Plug.Conn.Query

  test "from_params keeps only whitelisted keys and valid values" do
    invalid = %{
      "foo" => "1",
      "period" => "2026-03",
      "sort_order" => "bogus",
      "month" => "13",
      "year" => "20x6",
      "date" => "2026-02-30",
      "date_from" => "ontem",
      "date_to" => "2026-13-01",
      "account_id" => "x",
      "category_id" => ["nil"],
      "type" => "expense",
      "unmatched_transfers" => "false",
      "amount" => %{"min" => "1"},
      "search" => String.duplicate("é", 300)
    }

    filters = Filters.from_params(invalid)

    assert filters == %{Filters.defaults() | "search" => String.duplicate("é", 200)}
    refute Map.has_key?(filters, "foo")

    # Each fallback on its own, so one invalid value never hides another.
    for {key, value} <- [
          {"month", "0"},
          {"month", "3.0"},
          {"year", "02026"},
          {"year", "2026\n"},
          {"account_id", String.duplicate("a", 16)},
          {"account_id", "zzzzzzzz-zzzz-zzzz-zzzz-zzzzzzzzzzzz"},
          {"category_id", "Alimentação"},
          {"sort_order", nil},
          {"search", 42}
        ] do
      assert Filters.from_params(%{key => value}) == Filters.defaults(),
             "#{key}=#{inspect(value)}"
    end

    assert Filters.from_params(nil) == Filters.defaults()

    # Valid values are kept, in one canonical spelling each.
    account_id = Ecto.UUID.generate()
    category_id = Ecto.UUID.generate()

    assert Filters.from_params(%{
             "search" => "Padaria",
             "amount" => "12,50",
             "account_id" => String.upcase(account_id),
             "category_id" => category_id,
             "date" => "2026-02-28",
             "date_from" => "2026-02-01",
             "date_to" => "2026-02-28",
             "sort_order" => "asc",
             "type" => "debit",
             "month" => "03",
             "year" => "2026",
             "unmatched_transfers" => "true"
           }) == %{
             "search" => "Padaria",
             "period" => "2026-03",
             "account_id" => account_id,
             "category_id" => category_id,
             "date" => "2026-02-28",
             "date_from" => "2026-02-01",
             "date_to" => "2026-02-28",
             "amount" => "12,50",
             "sort_order" => "asc",
             "type" => "debit",
             "month" => "3",
             "year" => "2026",
             "unmatched_transfers" => "true"
           }

    assert Filters.from_params(%{"category_id" => "nil", "type" => "credit"}) ==
             %{Filters.defaults() | "category_id" => "nil", "type" => "credit"}
  end

  test "to_query round-trips through from_params" do
    assert Filters.to_query(Filters.defaults()) == []

    filters =
      Filters.from_params(%{
        "year" => "2026",
        "search" => "Pão & café = 100%",
        "month" => "3",
        "account_id" => Ecto.UUID.generate(),
        "category_id" => "nil",
        "type" => "credit",
        "sort_order" => "asc",
        "unmatched_transfers" => "true",
        "date" => "2026-03-10",
        "date_from" => "2026-03-01",
        "date_to" => "2026-03-31",
        "amount" => "10"
      })

    query = Filters.to_query(filters)
    keys = Enum.map(query, &elem(&1, 0))

    # Every non-default filter, in alphabetical key order, so one set of filters
    # always gives the same URL.
    assert keys == Enum.sort(keys)
    assert length(keys) == 12
    refute "period" in keys

    assert Filters.from_params(Map.new(query)) == filters
    assert query |> Query.encode() |> Query.decode() == Map.new(query)

    # Only what differs from the defaults travels, canonical however it came.
    assert Filters.to_query(%{
             Filters.defaults()
             | "month" => "03",
               "year" => "2026",
               "period" => "2026-03",
               "sort_order" => "desc"
           }) == [{"month", "3"}, {"year", "2026"}]

    assert Filters.to_query(%{Filters.defaults() | "sort_order" => "asc"}) ==
             [{"sort_order", "asc"}]
  end

  test "active?, map_filters and sync_period keep the screen's rules" do
    refute Filters.active?(Filters.defaults())
    # Sorting alone is a view of the full statement, not a filter.
    refute Filters.active?(%{Filters.defaults() | "sort_order" => "asc"})
    assert Filters.active?(%{Filters.defaults() | "search" => "x"})

    mapped = Filters.map_filters(%{Filters.defaults() | "search" => "x", "period" => "2026-03"})

    refute Map.has_key?(mapped, "period")
    assert mapped["search"] == "x"
    assert mapped["sort_order"] == "desc"

    assert Filters.sync_period(%{"month" => "3", "year" => "2026"})["period"] == "2026-03"
    assert Filters.sync_period(%{"month" => "", "year" => "2026"})["period"] == ""
    assert Filters.sync_period(%{"month" => "11"})["period"] == ""
  end
end
