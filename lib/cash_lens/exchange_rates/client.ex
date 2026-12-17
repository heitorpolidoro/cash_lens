defmodule CashLens.ExchangeRates.Client do
  @moduledoc """
  Fetches the latest BRL rate of a currency from Frankfurter (ECB reference
  rates; public, no key): `GET /v1/latest?base=<currency>&symbols=BRL`, which
  answers `{"base": "USD", "date": "2026-11-27", "rates": {"BRL": 5.33}}`.

  Configuration lives under `config :cash_lens, CashLens.ExchangeRates.Client`:
  `:base_url` (default `https://api.frankfurter.dev`, kept here rather than in
  config), `:receive_timeout` and `:req_options` (extra `Req` options; test
  config routes requests to a `Req.Test` stub with `plug:`).
  """

  @defaults [
    base_url: "https://api.frankfurter.dev",
    receive_timeout: 15_000,
    req_options: []
  ]

  @type reason :: {:http_status, pos_integer()} | :timeout | :malformed_body | :unexpected

  @doc """
  The BRL rate of one unit of `currency` and the source's quote date, or an
  error for a non-200 answer, a transport failure or a body without a positive
  `rates.BRL` and a valid `date`.
  """
  @spec fetch(String.t()) :: {:ok, %{rate: Decimal.t(), quoted_on: Date.t()}} | {:error, reason()}
  def fetch(currency) when is_binary(currency) do
    config = Keyword.merge(@defaults, Application.get_env(:cash_lens, __MODULE__, []))

    [
      method: :get,
      base_url: config[:base_url],
      url: "/v1/latest",
      params: [base: currency, symbols: "BRL"],
      receive_timeout: config[:receive_timeout],
      retry: false
    ]
    |> Req.new()
    |> Req.merge(config[:req_options])
    |> Req.request()
    |> handle()
  end

  defp handle({:ok, %Req.Response{status: 200, body: body}}), do: parse(body)
  defp handle({:ok, %Req.Response{status: status}}), do: {:error, {:http_status, status}}
  defp handle({:error, %Req.TransportError{}}), do: {:error, :timeout}
  defp handle({:error, _other}), do: {:error, :unexpected}

  defp parse(%{"rates" => %{"BRL" => rate}, "date" => date})
       when is_number(rate) and rate > 0 and is_binary(date) do
    case Date.from_iso8601(date) do
      {:ok, quoted_on} -> {:ok, %{rate: to_decimal(rate), quoted_on: quoted_on}}
      {:error, _} -> {:error, :malformed_body}
    end
  end

  defp parse(_body), do: {:error, :malformed_body}

  defp to_decimal(rate) when is_integer(rate), do: Decimal.new(rate)
  defp to_decimal(rate) when is_float(rate), do: Decimal.from_float(rate)
end
