defmodule Mix.Tasks.CashLens.Assistant.Ask do
  use Mix.Task
  @shortdoc "Asks the financial assistant a question and prints its answer"

  @usage "mix cash_lens.assistant.ask [--user <email>] \"<question>\""

  @moduledoc """
      #{@usage}

  Asks the read-only financial assistant one question for the user, in a new
  saved conversation, and prints the text of the answer. Needs
  `ANTHROPIC_API_KEY`; without it the assistant is disabled and the task fails.
  Any failure raises naming its reason.
  """

  alias CashLens.Assistant

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")
    {email, rest} = CashLens.Ownership.operator_parse_args(args)
    question = rest |> Enum.join(" ") |> String.trim()

    if question == "", do: Mix.raise("a question is required. Usage: #{@usage}")

    user = CashLens.Ownership.operator_user!(email)
    {:ok, conversation} = Assistant.start_conversation(user)

    case Assistant.ask(user, conversation, question) do
      {:ok, message} ->
        for %{"type" => "text", "text" => text} <- message.content do
          Mix.shell().info(text)
        end

      {:error, :disabled} ->
        Mix.raise("the assistant failed: disabled. Set ANTHROPIC_API_KEY to enable it.")

      {:error, reason} ->
        Mix.raise("the assistant failed: #{reason}")
    end
  end
end
