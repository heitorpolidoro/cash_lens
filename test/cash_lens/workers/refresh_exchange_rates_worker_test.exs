defmodule CashLens.Workers.RefreshExchangeRatesWorkerTest do
  use CashLens.DataCase, async: false
  use Oban.Testing, repo: CashLens.Repo

  import ExUnit.CaptureLog
  import CashLens.AccountsFixtures
  import CashLens.UsersFixtures

  alias CashLens.ExchangeRates
  alias CashLens.ExchangeRates.Client
  alias CashLens.Repo
  alias CashLens.Workers.RefreshExchangeRatesWorker

  @moduletag :no_current_user

  defp body(rate, date \\ "2026-11-27"),
    do: %{"base" => "USD", "date" => date, "rates" => %{"BRL" => rate}}

  # Counts requests per `base` currency in an Agent the stub can reach.
  defp counting_stub(answer) do
    {:ok, counter} = Agent.start_link(fn -> %{} end)

    Req.Test.stub(Client, fn conn ->
      currency = conn.query_params["base"]
      Agent.update(counter, &Map.update(&1, currency, 1, fn n -> n + 1 end))
      answer.(conn, currency)
    end)

    counter
  end

  defp requests(counter), do: Agent.get(counter, & &1)

  defp rate_of(user, currency) do
    Repo.with_user(user.id, fn -> ExchangeRates.get_rate(user, currency) end)
  end

  defp enabled_user_with(currencies) do
    user = user_fixture(enabled: true)
    for c <- currencies, do: account_fixture(%{user: user, currency: c})
    user
  end

  test "stores the rate and quote date for every user holding USD, fetching USD once" do
    a = enabled_user_with(["BRL", "USD"])
    b = enabled_user_with(["USD"])
    counter = counting_stub(fn conn, _ -> Req.Test.json(conn, body(5.33)) end)

    assert :ok = perform_job(RefreshExchangeRatesWorker, %{})

    assert requests(counter) == %{"USD" => 1}

    for user <- [a, b] do
      rate = rate_of(user, "USD")
      assert Decimal.equal?(rate.rate, Decimal.new("5.33"))
      assert rate.quoted_on == ~D[2026-11-27]
    end
  end

  test "closed accounts count, disabled users are skipped" do
    closed_holder = user_fixture(enabled: true)
    account_fixture(%{user: closed_holder, currency: "EUR", is_closed: true})
    disabled = user_fixture(enabled: false)
    account_fixture(%{user: disabled, currency: "USD"})
    counter = counting_stub(fn conn, _ -> Req.Test.json(conn, body(6.1)) end)

    assert :ok = perform_job(RefreshExchangeRatesWorker, %{})

    assert requests(counter) == %{"EUR" => 1}
    assert rate_of(closed_holder, "EUR")
    refute rate_of(disabled, "USD")
  end

  test "a failed fetch leaves the stored rate unchanged and returns an error" do
    user = enabled_user_with(["USD"])

    Repo.with_user(user.id, fn ->
      {:ok, _} =
        ExchangeRates.upsert_rate(user, "USD", %{
          rate: Decimal.new("5.00"),
          quoted_on: ~D[2026-11-20]
        })
    end)

    before = rate_of(user, "USD")

    Req.Test.stub(Client, fn conn ->
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{})
    end)

    log =
      capture_log(fn ->
        assert {:error, message} = perform_job(RefreshExchangeRatesWorker, %{})
        assert message =~ "USD"
      end)

    assert log =~ "USD"
    assert rate_of(user, "USD") == before
  end

  test "one failing currency does not stop the others" do
    user = enabled_user_with(["USD", "EUR"])

    counting_stub(fn conn, currency ->
      if currency == "EUR",
        do: Req.Test.transport_error(conn, :timeout),
        else: Req.Test.json(conn, body(5.5))
    end)

    capture_log(fn ->
      assert {:error, _} = perform_job(RefreshExchangeRatesWorker, %{})
    end)

    assert Decimal.equal?(rate_of(user, "USD").rate, Decimal.new("5.5"))
    refute rate_of(user, "EUR")
  end

  test "a run with only BRL accounts makes no request" do
    enabled_user_with(["BRL"])
    counter = counting_stub(fn conn, _ -> Req.Test.json(conn, body(5.0)) end)

    assert :ok = perform_job(RefreshExchangeRatesWorker, %{})
    assert requests(counter) == %{}
  end

  test "enqueue/0 inserts one job" do
    assert :ok = RefreshExchangeRatesWorker.enqueue()
    assert_enqueued(worker: RefreshExchangeRatesWorker)
  end

  test "enqueue/0 never fails the caller" do
    defmodule FailingOban do
      def insert(_changeset), do: {:error, :boom}
    end

    Application.put_env(:cash_lens, :oban_module, FailingOban)
    on_exit(fn -> Application.delete_env(:cash_lens, :oban_module) end)

    assert capture_log(fn -> assert :ok = RefreshExchangeRatesWorker.enqueue() end) =~ "boom"
  end
end
