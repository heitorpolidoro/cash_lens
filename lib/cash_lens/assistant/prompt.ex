defmodule CashLens.Assistant.Prompt do
  @moduledoc """
  Builds the Messages API request for the financial assistant.

  The system prompt is the approved `docs/tasks/assistant-system-prompt.md`,
  embedded at compile time so the running app does not read `docs/`. The system
  block and the last tool definition carry `cache_control`, which caches the
  system prompt and the whole tool list across requests.
  """

  alias CashLens.Assistant.Message
  alias CashLens.Assistant.Tools

  @system_prompt_path Path.expand("../../../docs/tasks/assistant-system-prompt.md", __DIR__)
  @external_resource @system_prompt_path
  @system_prompt File.read!(@system_prompt_path)

  @cache_control %{"type" => "ephemeral"}

  @doc """
  The request body for a conversation history: `system`, `tools`, `messages`
  and `max_tokens`. `model` is left to the client.
  """
  def params(messages, max_tokens) when is_list(messages) do
    %{
      "system" => system(),
      "tools" => tools(),
      "messages" => history(messages),
      "max_tokens" => max_tokens
    }
  end

  @doc "The system prompt as a one-element block list, cached."
  def system do
    [%{"type" => "text", "text" => @system_prompt, "cache_control" => @cache_control}]
  end

  @doc "`Tools.definitions/0` with `cache_control` on the last definition only."
  def tools do
    {init, [last]} = Enum.split(Tools.definitions(), -1)
    init ++ [Map.put(last, "cache_control", @cache_control)]
  end

  @doc """
  Maps saved messages to `%{"role", "content"}`, merging consecutive messages of
  the same role (contents concatenated in order). A history left ending on a
  user turn by an earlier error stays a valid request when the next question
  follows it.
  """
  def history(messages) do
    messages
    |> Enum.chunk_by(fn %Message{role: role} -> role end)
    |> Enum.map(fn [%Message{role: role} | _] = chunk ->
      %{"role" => role, "content" => Enum.flat_map(chunk, & &1.content)}
    end)
  end

  @doc """
  The content of a user message: the text as typed, then a `<tela_atual>`
  block when `screen_context` is a non-blank string or a non-empty map.
  """
  def user_content(text, screen_context) do
    [text_block(text) | screen_context_blocks(screen_context)]
  end

  defp screen_context_blocks(context) when is_binary(context) do
    if String.trim(context) == "", do: [], else: [tela_atual(context)]
  end

  defp screen_context_blocks(context) when is_map(context) and map_size(context) > 0,
    do: [tela_atual(Jason.encode!(context, pretty: true))]

  defp screen_context_blocks(_context), do: []

  defp tela_atual(body), do: text_block("<tela_atual>\n" <> body <> "\n</tela_atual>")

  @doc false
  def text_block(text), do: %{"type" => "text", "text" => text}
end
