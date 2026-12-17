defmodule CashLens.ExchangeRatesTest do
  use CashLens.DataCase, async: false

  import ExUnit.CaptureLog
  import CashLens.UsersFixtures

  alias CashLens.ExchangeRates
  alias CashLens.ExchangeRates.ExchangeRate
  alias CashLens.Repo
  alias CashLens.Users.User

  setup %{current_user_id: user_id} do
    {:ok, user: Repo.get!(User, user_id)}
  end

  defp d(value), do: Decimal.new(value)

  describe "upsert_rate/3" do
    test "stores the rate, quote date and fetch time", %{user: user} do
      assert {:ok, %ExchangeRate{} = rate} =
               ExchangeRates.upsert_rate(user, "USD", %{
                 rate: d("5.33"),
                 quoted_on: ~D[2026-11-27]
               })

      assert rate.user_id == user.id
      assert rate.currency == "USD"
      assert Decimal.equal?(rate.rate, d("5.33"))
      assert rate.quoted_on == ~D[2026-11-27]
      assert %DateTime{} = rate.fetched_at
    end

    test "replaces the row of the same currency instead of adding one", %{user: user} do
      {:ok, _} =
        ExchangeRates.upsert_rate(user, "USD", %{rate: d("5.00"), quoted_on: ~D[2026-11-26]})

      {:ok, _} =
        ExchangeRates.upsert_rate(user, "USD", %{rate: d("5.40"), quoted_on: ~D[2026-11-27]})

      assert [%ExchangeRate{} = row] = Repo.all(ExchangeRate)
      assert Decimal.equal?(row.rate, d("5.40"))
      assert row.quoted_on == ~D[2026-11-27]
    end

    test "rejects a rate that is not positive", %{user: user} do
      for bad <- [d("0"), d("-1.5"), nil] do
        assert {:error, changeset} =
                 ExchangeRates.upsert_rate(user, "USD", %{rate: bad, quoted_on: ~D[2026-11-27]})

        assert %{rate: [_]} = errors_on(changeset)
      end
    end

    test "rejects an unsupported currency", %{user: user} do
      assert {:error, changeset} =
               ExchangeRates.upsert_rate(user, "XYZ", %{rate: d("1"), quoted_on: ~D[2026-11-27]})

      assert %{currency: [_]} = errors_on(changeset)
    end
  end

  describe "latest_rates/1" do
    test "always holds BRL at 1 and the stored rates", %{user: user} do
      assert ExchangeRates.latest_rates(user) == %{"BRL" => d("1")}

      {:ok, _} =
        ExchangeRates.upsert_rate(user, "USD", %{rate: d("5.00"), quoted_on: ~D[2026-11-27]})

      rates = ExchangeRates.latest_rates(user)
      assert Decimal.equal?(rates["USD"], d("5.00"))
      assert Decimal.equal?(rates["BRL"], d("1"))
    end

    test "never returns another user's rates", %{user: user} do
      other = user_fixture()

      Repo.with_user(other.id, fn ->
        {:ok, _} =
          ExchangeRates.upsert_rate(other, "USD", %{rate: d("9.99"), quoted_on: ~D[2026-11-27]})
      end)

      assert ExchangeRates.latest_rates(user) == %{"BRL" => d("1")}
      assert ExchangeRates.get_rate(user, "USD") == nil

      # Even when the app-level filter is asked for the other user while pinned
      # to this one, row-level security hides the row.
      assert ExchangeRates.latest_rates(other) == %{"BRL" => d("1")}
    end
  end

  describe "rates_for/2" do
    test "reads the stored rates only when a currency is not BRL", %{user: user} do
      {:ok, _} =
        ExchangeRates.upsert_rate(user, "USD", %{rate: d("5.00"), quoted_on: ~D[2026-11-27]})

      assert ExchangeRates.rates_for(user, ["BRL", nil]) == %{"BRL" => d("1")}
      assert Decimal.equal?(ExchangeRates.rates_for(user, ["BRL", "USD"])["USD"], d("5.00"))
    end
  end

  describe "rate_details_for/2" do
    test "the stored non-BRL rates with their quote dates, only when needed", %{user: user} do
      {:ok, _} =
        ExchangeRates.upsert_rate(user, "USD", %{rate: d("5.33"), quoted_on: ~D[2026-11-27]})

      assert ExchangeRates.rate_details_for(user, ["BRL", nil]) == %{}

      assert %{"USD" => %{rate: rate, quoted_on: ~D[2026-11-27]}} =
               ExchangeRates.rate_details_for(user, ["BRL", "USD"])

      assert Decimal.equal?(rate, d("5.33"))
    end

    test "rates_of/1 turns the details into a rates map with BRL at 1" do
      details = %{"USD" => %{rate: d("5.33"), quoted_on: ~D[2026-11-27]}}
      assert ExchangeRates.rates_of(details) == %{"BRL" => d("1"), "USD" => d("5.33")}
      assert ExchangeRates.rates_of(%{}) == %{"BRL" => d("1")}
    end
  end

  describe "convert/3" do
    test "multiplies by the rate and rounds half-up to 2 places" do
      rates = %{"BRL" => d("1"), "USD" => d("5.333")}

      assert Decimal.equal?(ExchangeRates.convert(d("100.00"), "USD", rates), d("533.30"))
      # 0.001 * 5 = 0.005: half-up gives 0.01 (half-even would give 0.00).
      assert Decimal.equal?(
               ExchangeRates.convert(d("0.001"), "USD", %{"USD" => d("5")}),
               d("0.01")
             )
    end

    test "leaves a BRL amount untouched" do
      assert Decimal.equal?(ExchangeRates.convert(d("12.345"), "BRL", %{}), d("12.345"))
    end

    test "is nil for a currency without a rate, and nil amounts count as zero" do
      assert ExchangeRates.convert(d("10"), "USD", %{"BRL" => d("1")}) == nil
      assert Decimal.equal?(ExchangeRates.convert(nil, "BRL", %{}), d("0"))
    end
  end

  describe "sum_in_brl/2" do
    test "converts each amount before summing" do
      rates = %{"BRL" => d("1"), "USD" => d("5.00")}

      assert Decimal.equal?(
               ExchangeRates.sum_in_brl([{d("1000.00"), "BRL"}, {d("100.00"), "USD"}], rates),
               d("1500.00")
             )
    end

    test "leaves out a currency without a rate and warns naming it" do
      log =
        capture_log(fn ->
          total =
            ExchangeRates.sum_in_brl(
              [{d("1000.00"), "BRL"}, {d("100.00"), "USD"}, {d("1.00"), "USD"}],
              %{"BRL" => d("1")}
            )

          assert Decimal.equal?(total, d("1000.00"))
        end)

      assert log =~ "USD"
      # One warning per missing currency, not one per amount.
      assert length(Regex.scan(~r/USD/, log)) == 1
    end

    test "is zero for no amounts" do
      assert Decimal.equal?(ExchangeRates.sum_in_brl([], %{"BRL" => d("1")}), d("0"))
    end
  end

  describe "warn_missing/2" do
    test "warns once per currency without a rate, and returns them" do
      log =
        capture_log(fn ->
          assert ExchangeRates.warn_missing(["USD", "BRL", "EUR", "USD"], %{"BRL" => d("1")}) ==
                   ["EUR", "USD"]
        end)

      assert log =~ "USD"
      assert log =~ "EUR"
    end

    test "says nothing when every rate is known" do
      assert capture_log(fn ->
               assert ExchangeRates.warn_missing(["BRL"], %{"BRL" => d("1")}) == []
             end) == ""
    end
  end
end
