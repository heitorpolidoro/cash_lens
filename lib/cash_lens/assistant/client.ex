defmodule CashLens.Assistant.Client do
  @moduledoc """
  Behaviour and facade for the assistant's language-model client.

  The facade dispatches to the implementation named by
  `config :cash_lens, :assistant_client` (`CashLens.Assistant.AnthropicClient`
  by default, `CashLens.Assistant.ClientMock` in test).

  Every failure is returned as one atom from `t:reason/0`, never raised:

    * `:disabled` — no API key is configured; no request was sent.
    * `:no_credits` — the account has no credit balance (billing).
    * `:rate_limited` — still rate limited after the retries.
    * `:unavailable` — the API is overloaded or failing (529/5xx) after the retries.
    * `:auth` — the key was rejected (401/403).
    * `:timeout` — transport failure (timeout, refused, closed, DNS).
    * `:invalid_request` — any other 400.
    * `:unexpected` — anything else (other 4xx, undecodable body).
  """

  @type reason ::
          :disabled
          | :no_credits
          | :rate_limited
          | :unavailable
          | :auth
          | :timeout
          | :invalid_request
          | :unexpected

  @doc "Whether the client is configured to send requests."
  @callback enabled?() :: boolean()

  @doc """
  Sends one Messages API request. `params` is the request body (`messages`,
  `system`, `tools`, `max_tokens`, ...); the decoded response body is returned
  as is.
  """
  @callback create_message(params :: map(), opts :: keyword()) ::
              {:ok, map()} | {:error, reason()}

  @spec enabled?() :: boolean()
  def enabled?, do: impl().enabled?()

  @spec create_message(map(), keyword()) :: {:ok, map()} | {:error, reason()}
  def create_message(params, opts \\ []), do: impl().create_message(params, opts)

  defp impl, do: Application.get_env(:cash_lens, :assistant_client)
end
