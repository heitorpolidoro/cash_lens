defmodule CashLens.Assistant.ConversationLoop do
  @moduledoc """
  The tool-use loop behind `CashLens.Assistant.ask/4`.

  After the user message is saved, each round sends the full history to the
  client, saves the assistant reply, and — on `tool_use` — runs every requested
  tool and saves their results as one `"user"` message before the next round.
  Every message is saved as it happens, so an error keeps what came before, and
  no saved `tool_use` is ever left without its `tool_result`.

  `max_iterations` (config `:cash_lens, CashLens.Assistant`) caps the number of
  requests per question; `max_tokens` is sent with each request.
  """

  require Logger

  alias CashLens.Assistant
  alias CashLens.Assistant.Client
  alias CashLens.Assistant.Message
  alias CashLens.Assistant.Prompt
  alias CashLens.Assistant.Tools

  @default_max_iterations 8
  @default_max_tokens 4096

  @truncated_notice "(Resposta incompleta: o limite de tamanho foi atingido. " <>
                      "Peça para eu continuar.)"

  @doc """
  Saves the user message with `content` and runs the loop. Returns the final
  assistant message or `{:error, reason}`.
  """
  def run(user, conversation, content) do
    with {:ok, _message} <- append(user, conversation, "user", content) do
      loop(user, conversation, 1, config(:max_iterations, @default_max_iterations))
    end
  end

  @doc """
  Runs the loop on the saved history as it is, saving no new user message.
  Behind `CashLens.Assistant.retry/2`.
  """
  def resume(user, conversation) do
    loop(user, conversation, 1, config(:max_iterations, @default_max_iterations))
  end

  defp loop(user, conversation, call, max_iterations) do
    params =
      Prompt.params(
        Assistant.list_messages(user, conversation),
        config(:max_tokens, @default_max_tokens)
      )

    case Client.create_message(params, []) do
      {:ok, body} -> handle_reply(user, conversation, body, call, max_iterations)
      {:error, reason} -> {:error, reason}
    end
  end

  defp handle_reply(user, conversation, %{"stop_reason" => "max_tokens"} = body, _, _) do
    content =
      (body["content"] || [])
      |> Enum.reject(&match?(%{"type" => "tool_use"}, &1))
      |> Kernel.++([Prompt.text_block(@truncated_notice)])

    append(user, conversation, "assistant", content, "max_tokens")
  end

  defp handle_reply(user, conversation, %{"stop_reason" => "tool_use"} = body, call, max) do
    with {:ok, message} <-
           append(user, conversation, "assistant", body["content"], "tool_use"),
         {:ok, _results} <-
           append(user, conversation, "user", tool_results(user, message)) do
      if call >= max do
        Logger.warning(
          "assistant conversation #{conversation.id} reached max_iterations (#{max})"
        )

        {:error, :max_iterations}
      else
        loop(user, conversation, call + 1, max)
      end
    end
  end

  defp handle_reply(user, conversation, body, _call, _max) do
    append(user, conversation, "assistant", body["content"], body["stop_reason"])
  end

  defp tool_results(user, %Message{content: content}) do
    for %{"type" => "tool_use", "id" => id} = block <- content do
      case Tools.execute(user, block["name"], block["input"]) do
        {:ok, result} ->
          tool_result(id, result)

        {:error, result} ->
          id |> tool_result(result) |> Map.put("is_error", true)
      end
    end
  end

  defp tool_result(id, result) do
    %{"type" => "tool_result", "tool_use_id" => id, "content" => Jason.encode!(result)}
  end

  defp append(user, conversation, role, content, stop_reason \\ nil) do
    attrs = %{role: role, content: content, stop_reason: stop_reason}

    case Assistant.append_message(user, conversation, attrs) do
      {:ok, message} ->
        {:ok, message}

      {:error, %Ecto.Changeset{} = changeset} ->
        fields = changeset.errors |> Keyword.keys() |> Enum.uniq() |> Enum.map(&to_string/1)

        Logger.error(
          "assistant conversation #{conversation.id} failed to save a #{role} message: " <>
            "invalid #{Enum.join(fields, ", ")}"
        )

        # The one place :storage_failed is reported; ask/4 does not report it again.
        Sentry.capture_message("Assistant message could not be saved",
          extra: %{conversation_id: conversation.id, role: role, errors: fields}
        )

        {:error, :storage_failed}
    end
  end

  defp config(key, default) do
    :cash_lens |> Application.get_env(Assistant, []) |> Keyword.get(key, default)
  end
end
