defmodule CashLens.Assistant.AnthropicClient do
  @moduledoc """
  `CashLens.Assistant.Client` implementation for the Anthropic Messages API
  (`POST /v1/messages`), built on `Req`.

  Configuration lives under `config :cash_lens, CashLens.Assistant.AnthropicClient`:

    * `:api_key` — blank or `nil` disables the client.
    * `:model` — used when the caller's params carry no `model`.
    * `:base_url`, `:receive_timeout`, `:req_options` (extra `Req` options;
      test config routes requests to a `Req.Test` stub with `plug:`).
    * `:max_rate_limit_retries`, `:max_unavailable_retries`, `:backoff_base_ms`,
      `:retry_after_cap_ms` — the retry policy.
    * `:sleep` — a one-arity function used to wait (default `Process.sleep/1`).

  Failures are classified into `t:CashLens.Assistant.Client.reason/0` and logged
  at `:warning` with the reason, status, Anthropic error type and request-id only:
  never the key, the request body or the response message. `:auth`,
  `:invalid_request` and `:unexpected` are also reported to Sentry.
  """

  @behaviour CashLens.Assistant.Client

  require Logger

  @api_version "2023-06-01"
  @reported [:auth, :invalid_request, :unexpected]

  @defaults [
    base_url: "https://api.anthropic.com",
    model: "claude-opus-5-5",
    receive_timeout: 120_000,
    max_rate_limit_retries: 3,
    max_unavailable_retries: 2,
    backoff_base_ms: 1_000,
    retry_after_cap_ms: 30_000,
    req_options: []
  ]

  @impl true
  def enabled?, do: present?(config()[:api_key])

  @impl true
  def create_message(params, opts) when is_map(params) and is_list(opts) do
    config = config()

    if present?(config[:api_key]) do
      request = build_request(params, opts, config)
      attempt(request, config, 0)
    else
      {:error, :disabled}
    end
  end

  defp config do
    Keyword.merge(@defaults, Application.get_env(:cash_lens, __MODULE__, []))
  end

  defp present?(key), do: is_binary(key) and String.trim(key) != ""

  defp build_request(params, opts, config) do
    body =
      if Map.has_key?(params, :model) or Map.has_key?(params, "model"),
        do: params,
        else: Map.put(params, :model, config[:model])

    Req.new(
      method: :post,
      base_url: config[:base_url],
      url: "/v1/messages",
      json: body,
      headers: [{"x-api-key", config[:api_key]}, {"anthropic-version", @api_version}],
      receive_timeout: Keyword.get(opts, :receive_timeout, config[:receive_timeout]),
      retry: false
    )
    |> Req.merge(config[:req_options])
  end

  defp attempt(request, config, retries) do
    outcome =
      case Req.request(request) do
        {:ok, %Req.Response{} = response} -> classify(response)
        {:error, %Req.TransportError{}} -> {:error, :timeout, %{}}
        {:error, _other} -> {:error, :unexpected, %{}}
      end

    case outcome do
      {:ok, body} ->
        {:ok, body}

      {:error, reason, meta} ->
        case retry_delay(reason, meta, config, retries) do
          {:retry, ms} ->
            Keyword.get(config, :sleep, &Process.sleep/1).(ms)
            attempt(request, config, retries + 1)

          :give_up ->
            report(reason, meta)
            {:error, reason}
        end
    end
  end

  defp classify(%Req.Response{status: 200, body: body}) when is_map(body), do: {:ok, body}

  defp classify(%Req.Response{status: status, body: body} = response) do
    error = if is_map(body) and is_map(body["error"]), do: body["error"], else: %{}

    meta = %{
      status: status,
      error_type: error["type"],
      request_id: header(response, "request-id"),
      retry_after: header(response, "retry-after")
    }

    {:error, reason(status, error["type"], error["message"]), meta}
  end

  defp reason(_status, "billing_error", _message), do: :no_credits
  defp reason(402, _type, _message), do: :no_credits

  defp reason(400, "invalid_request_error", message) when is_binary(message) do
    if message =~ ~r/credit balance/i, do: :no_credits, else: :invalid_request
  end

  defp reason(429, _type, _message), do: :rate_limited
  defp reason(_status, "rate_limit_error", _message), do: :rate_limited
  defp reason(_status, "overloaded_error", _message), do: :unavailable
  defp reason(status, _type, _message) when status >= 500, do: :unavailable
  defp reason(status, _type, _message) when status in [401, 403], do: :auth
  defp reason(400, _type, _message), do: :invalid_request
  defp reason(_status, _type, _message), do: :unexpected

  defp header(response, name), do: response |> Req.Response.get_header(name) |> List.first()

  defp retry_delay(:rate_limited, meta, config, retries) do
    cond do
      retries >= config[:max_rate_limit_retries] ->
        :give_up

      ms = retry_after_ms(meta[:retry_after]) ->
        if ms > config[:retry_after_cap_ms], do: :give_up, else: {:retry, ms}

      true ->
        {:retry, backoff(config, retries)}
    end
  end

  defp retry_delay(:unavailable, _meta, config, retries) do
    if retries < config[:max_unavailable_retries],
      do: {:retry, backoff(config, retries)},
      else: :give_up
  end

  defp retry_delay(_reason, _meta, _config, _retries), do: :give_up

  defp retry_after_ms(nil), do: nil

  defp retry_after_ms(value) do
    case Integer.parse(String.trim(value)) do
      {seconds, ""} when seconds >= 0 -> seconds * 1_000
      _ -> nil
    end
  end

  defp backoff(config, retries), do: config[:backoff_base_ms] * Integer.pow(2, retries)

  defp report(reason, meta) do
    status = meta[:status]
    error_type = meta[:error_type]
    request_id = meta[:request_id]

    Logger.warning(
      "Anthropic request failed: reason=#{reason} status=#{inspect(status)} " <>
        "error_type=#{inspect(error_type)} request_id=#{inspect(request_id)}"
    )

    if reason in @reported do
      Sentry.capture_message("Anthropic API request failed: #{reason}",
        extra: %{
          reason: Atom.to_string(reason),
          status: status,
          error_type: error_type,
          request_id: request_id
        }
      )
    end

    :ok
  end
end
