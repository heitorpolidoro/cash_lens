defmodule CashLens.ExchangeRates.ClientTest do
  # Not async: the Req.Test stub is global to the test process tree here.
  use ExUnit.Case, async: false

  alias CashLens.ExchangeRates.Client

  @body %{"amount" => 1.0, "base" => "USD", "date" => "2026-11-27", "rates" => %{"BRL" => 5.33}}

  test "a 200 Frankfurter body yields the BRL rate and its quote date" do
    Req.Test.stub(Client, fn conn ->
      assert conn.request_path == "/v1/latest"
      assert conn.query_params == %{"base" => "USD", "symbols" => "BRL"}
      Req.Test.json(conn, @body)
    end)

    assert {:ok, %{rate: rate, quoted_on: ~D[2026-11-27]}} = Client.fetch("USD")
    assert Decimal.equal?(rate, Decimal.new("5.33"))
  end

  test "an integer rate is read too" do
    Req.Test.stub(Client, fn conn ->
      Req.Test.json(conn, %{@body | "rates" => %{"BRL" => 6}})
    end)

    assert {:ok, %{rate: rate}} = Client.fetch("EUR")
    assert Decimal.equal?(rate, Decimal.new(6))
  end

  test "a non-200 answer is an error" do
    Req.Test.stub(Client, fn conn ->
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{"message" => "boom"})
    end)

    assert {:error, {:http_status, 500}} = Client.fetch("USD")
  end

  test "a timeout is an error" do
    Req.Test.stub(Client, &Req.Test.transport_error(&1, :timeout))

    assert {:error, :timeout} = Client.fetch("USD")
  end

  test "a body without rates.BRL is an error" do
    for body <- [%{"rates" => %{}}, %{"date" => "2026-11-27"}, %{@body | "date" => "nope"}] do
      Req.Test.stub(Client, &Req.Test.json(&1, body))
      assert {:error, :malformed_body} = Client.fetch("USD")
    end
  end

  test "a non-positive rate is an error" do
    Req.Test.stub(Client, &Req.Test.json(&1, %{@body | "rates" => %{"BRL" => 0}}))
    assert {:error, :malformed_body} = Client.fetch("USD")
  end
end
