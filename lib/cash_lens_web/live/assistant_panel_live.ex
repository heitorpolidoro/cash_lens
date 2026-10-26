defmodule CashLensWeb.AssistantPanelLive do
  @moduledoc """
  The financial assistant's floating button and side chat panel.

  Rendered from the app layout as a sticky LiveView (`id: "assistant-panel"`),
  so live navigation keeps it running: the open state, the typed text and a
  pending reply survive. Across full page loads the `AssistantPanel` JS hook
  keeps the conversation id and the open state in `localStorage` and sends them
  back with the `"restore"` event.

  Questions run in the background (`CashLens.Assistant.Runner`); the panel
  learns the outcome only from the `{:assistant_reply, id, result}` broadcast on
  the conversation's topic. Each failure reason maps to a fixed Portuguese
  notice, some with a "Tentar de novo" button.
  """
  use CashLensWeb, :live_view

  alias CashLens.Assistant
  alias CashLens.Assistant.Client
  alias CashLens.Assistant.Message
  alias CashLens.Assistant.Runner
  alias CashLensWeb.AssistantMarkdown

  on_mount {CashLensWeb.UserAuth, :require_enabled_user}

  @examples [
    "Onde posso economizar este mês?",
    "Por que setembro foi pior que agosto?",
    "Vou ficar no negativo antes do salário?"
  ]

  @busy "O assistente está ocupado, tente de novo em instantes."
  @generic {"Algo deu errado ao falar com o assistente. Tente de novo.", true}

  # reason => {text, offers "Tentar de novo"}
  @errors %{
    no_credits:
      {"Os créditos da API do Claude acabaram. Recarregue em console.anthropic.com, em Billing.",
       false},
    rate_limited: {@busy, true},
    unavailable: {@busy, true},
    timeout: {"O assistente demorou demais para responder. Tente de novo.", true},
    auth: {"Chave da API inválida ou ausente. Confira ANTHROPIC_API_KEY.", false},
    max_iterations:
      {"A análise ficou longa demais e foi interrompida. Tente reformular a pergunta.", true}
  }

  @max_location_bytes 2048

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       open: false,
       enabled: Client.enabled?(),
       conversation: nil,
       items: [],
       pending: false,
       error: nil,
       draft: "",
       examples: @examples
     ), layout: false}
  end

  @impl true
  def handle_event("open", _params, socket), do: {:noreply, assign(socket, open: true)}

  def handle_event("close", _params, socket), do: {:noreply, assign(socket, open: false)}

  def handle_event("restore", params, socket) do
    socket = assign(socket, open: params["open"] == true)

    case params["conversation_id"] do
      id when is_binary(id) and id != "" -> {:noreply, restore(socket, id)}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("draft", params, socket),
    do: {:noreply, assign(socket, draft: params["message"] || "")}

  def handle_event("fill", %{"text" => text}, socket),
    do: {:noreply, assign(socket, draft: text)}

  def handle_event("send", params, socket) do
    text = String.trim(params["message"] || "")

    if text == "" or socket.assigns.pending or not socket.assigns.enabled do
      {:noreply, socket}
    else
      {:noreply, send_question(socket, text, params["location"])}
    end
  end

  def handle_event("retry", _params, socket) do
    %{conversation: conversation, pending: pending, error: error} = socket.assigns

    if conversation && error && not pending do
      {:ok, _pid} = Runner.retry(socket.assigns.current_user, conversation)
      {:noreply, assign(socket, pending: true, error: nil)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("new_conversation", _params, socket) do
    if socket.assigns.pending do
      {:noreply, socket}
    else
      {:noreply, socket |> unsubscribe() |> assign(conversation: nil, items: [], error: nil)}
    end
  end

  @impl true
  def handle_info({:assistant_reply, id, result}, socket) do
    case socket.assigns.conversation do
      %{id: ^id} = conversation -> {:noreply, apply_reply(socket, conversation, result)}
      _ -> {:noreply, socket}
    end
  end

  defp apply_reply(socket, conversation, result) do
    socket = assign(socket, pending: false, items: load_items(socket, conversation))

    case result do
      {:error, :disabled} -> assign(socket, enabled: false, error: nil)
      # A retry that found the reply already saved: the reload shows it.
      {:error, :nothing_to_retry} -> assign(socket, error: nil)
      {:error, reason} -> assign(socket, error: reason)
      _ok -> assign(socket, error: nil)
    end
  end

  defp restore(socket, id) do
    user = socket.assigns.current_user

    case Assistant.get_conversation(user, id) do
      {:ok, conversation} ->
        socket
        |> unsubscribe()
        |> subscribe(conversation)
        |> assign(
          conversation: conversation,
          items: load_items(socket, conversation),
          pending: Runner.running?(conversation.id),
          error: nil
        )

      {:error, :not_found} ->
        push_event(socket, "assistant:forget", %{})
    end
  end

  defp send_question(socket, text, location) do
    user = socket.assigns.current_user

    case ensure_conversation(socket) do
      {:ok, socket} ->
        context = location_context(user, location)
        {:ok, _pid} = Runner.ask(user, socket.assigns.conversation, text, context)

        socket
        |> assign(
          items: socket.assigns.items ++ [optimistic_item(text)],
          pending: true,
          error: nil,
          draft: ""
        )
        |> push_event("assistant:sent", %{})

      {:error, _changeset} ->
        assign(socket, error: :storage_failed)
    end
  end

  defp ensure_conversation(%{assigns: %{conversation: nil}} = socket) do
    with {:ok, conversation} <- Assistant.start_conversation(socket.assigns.current_user) do
      {:ok, socket |> subscribe(conversation) |> assign(conversation: conversation)}
    end
  end

  defp ensure_conversation(socket), do: {:ok, socket}

  defp subscribe(socket, conversation) do
    :ok = Runner.subscribe(socket.assigns.current_user, conversation)
    socket
  end

  defp unsubscribe(%{assigns: %{conversation: nil}} = socket), do: socket

  defp unsubscribe(socket) do
    Runner.unsubscribe(socket.assigns.current_user, socket.assigns.conversation)
    socket
  end

  # `window.location.pathname + search`, as the hook sends it.
  defp location_context(user, "/" <> _ = location)
       when byte_size(location) <= @max_location_bytes do
    %URI{path: path, query: query} = URI.parse(location)
    Assistant.screen_context(user, path, decode_query(query))
  end

  defp location_context(_user, _location), do: nil

  defp decode_query(nil), do: %{}
  defp decode_query(query), do: URI.decode_query(query)

  defp load_items(socket, conversation) do
    socket.assigns.current_user
    |> Assistant.list_messages(conversation)
    |> Enum.flat_map(&to_item/1)
  end

  # A user message shows only what was typed (its first text block, never the
  # <tela_atual> block); one holding only tool results is not shown. An
  # assistant message shows its text blocks, rendered once here as sanitized
  # Markdown (`AssistantMarkdown`); one with no text is not shown.
  defp to_item(%Message{role: "user", content: content} = message) do
    case Enum.find(content, &text_block?/1) do
      %{"text" => text} -> [%{id: message.id, role: "user", text: text, incomplete: false}]
      nil -> []
    end
  end

  defp to_item(%Message{role: "assistant", content: content} = message) do
    case content |> Enum.filter(&text_block?/1) |> Enum.map_join("\n\n", & &1["text"]) do
      "" ->
        []

      text ->
        [
          %{
            id: message.id,
            role: "assistant",
            text: text,
            html: AssistantMarkdown.to_html(text),
            incomplete: Assistant.incomplete?(message)
          }
        ]
    end
  end

  defp text_block?(%{"type" => "text", "text" => text}) when is_binary(text), do: true
  defp text_block?(_block), do: false

  defp optimistic_item(text) do
    %{
      id: "pending-#{System.unique_integer([:positive])}",
      role: "user",
      text: text,
      incomplete: false
    }
  end

  attr :reason, :atom, required: true

  defp error_notice(assigns) do
    {text, retry?} = Map.get(@errors, assigns.reason, @generic)
    assigns = assign(assigns, text: text, retry?: retry?)

    ~H"""
    <div
      id="assistant-error"
      role="alert"
      class="flex items-start gap-2 bg-rose-50 border border-rose-200 text-rose-800 rounded-xl px-3 py-2 text-xs"
    >
      <.icon name="hero-exclamation-circle" class="size-4 shrink-0 mt-0.5" />
      <div class="flex-1">
        {@text}
        <div :if={@retry?}>
          <button
            type="button"
            phx-click="retry"
            class="mt-2 inline-flex items-center gap-1 font-bold text-rose-700 bg-white border border-rose-200 rounded-lg px-2 py-1 hover:bg-rose-100 transition"
          >
            <.icon name="hero-arrow-path" class="size-3" /> Tentar de novo
          </button>
        </div>
      </div>
    </div>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div
      id="assistant-root"
      phx-hook="AssistantPanel"
      data-open={to_string(@open)}
      data-conversation-id={@conversation && @conversation.id}
    >
      <button
        type="button"
        phx-click="open"
        aria-label="Abrir assistente financeiro"
        title="Assistente financeiro"
        class="fixed bottom-5 right-5 z-30 h-14 w-14 rounded-full bg-blue-600 hover:bg-blue-700 text-white shadow-lg flex items-center justify-center transition"
      >
        <.icon name="hero-sparkles" class="size-6" />
      </button>

      <aside
        id="assistant-drawer"
        aria-label="Assistente financeiro"
        class={[
          "fixed inset-y-0 right-0 z-50 w-full sm:w-[420px] bg-white border-l border-slate-200 shadow-2xl flex-col text-sm text-slate-800",
          if(@open, do: "flex", else: "hidden")
        ]}
      >
        <header class="h-16 px-4 border-b border-slate-200 flex items-center justify-between gap-2 shrink-0">
          <div class="flex items-center gap-2 min-w-0">
            <span class="w-8 h-8 shrink-0 rounded-xl bg-blue-50 text-blue-600 flex items-center justify-center">
              <.icon name="hero-sparkles" class="size-4" />
            </span>
            <span class="font-black text-slate-900 truncate">Assistente financeiro</span>
          </div>
          <div class="flex items-center gap-1 shrink-0">
            <button
              type="button"
              phx-click="new_conversation"
              disabled={@pending}
              class="text-xs font-bold text-slate-600 hover:text-blue-600 hover:bg-slate-100 px-2 py-1.5 rounded-lg transition flex items-center gap-1 disabled:opacity-40 disabled:pointer-events-none"
            >
              <.icon name="hero-plus" class="size-3.5" /> Nova conversa
            </button>
            <button
              type="button"
              phx-click="close"
              aria-label="Fechar assistente"
              class="p-1.5 rounded-lg text-slate-500 hover:text-slate-800 hover:bg-slate-100 transition"
            >
              <.icon name="hero-x-mark" class="size-5" />
            </button>
          </div>
        </header>

        <div
          id="assistant-history"
          data-assistant-history
          class="flex-1 overflow-y-auto p-4 space-y-3 bg-slate-50"
        >
          <div :if={@items == [] and not @pending} class="text-center text-slate-500 mt-8 space-y-3">
            <.icon name="hero-sparkles" class="size-8 text-blue-500" />
            <p class="font-semibold text-slate-700">
              Pergunte sobre seus gastos, contas e previsão.
            </p>
            <p class="text-xs">Eu leio seus dados do Cash Lens e não altero nada.</p>
            <div :if={@enabled} class="space-y-2 pt-2">
              <button
                :for={example <- @examples}
                type="button"
                phx-click="fill"
                phx-value-text={example}
                class="w-full text-left text-xs bg-white border border-slate-200 hover:border-blue-300 rounded-xl px-3 py-2 transition"
              >
                {example}
              </button>
            </div>
          </div>

          <div
            :for={item <- @items}
            id={"assistant-message-#{item.id}"}
            data-role={item.role}
            class={["flex", if(item.role == "user", do: "justify-end", else: "justify-start")]}
          >
            <div class={[
              "max-w-[85%] rounded-2xl px-3 py-2",
              if(item.role == "user",
                do: "bg-blue-600 text-white rounded-br-md",
                else: "bg-white border border-slate-200 text-slate-800 rounded-bl-md"
              )
            ]}>
              <%!-- Assistant: HTML from AssistantMarkdown, already sanitized.
                   User: plain text with its line breaks, escaped by HEEx, never Markdown. --%>
              <div
                :if={item.role == "assistant"}
                class="assistant-markdown overflow-x-auto min-w-0 break-words"
              >
                {item.html}
              </div>
              <p :if={item.role == "user"} class="whitespace-pre-wrap break-words">{item.text}</p>
              <div
                :if={item.incomplete}
                class="mt-2 inline-flex items-center gap-1 text-[11px] font-bold text-amber-700 bg-amber-50 border border-amber-200 rounded-full px-2 py-0.5"
              >
                <.icon name="hero-exclamation-triangle" class="size-3" /> Resposta incompleta
              </div>
            </div>
          </div>

          <div :if={@pending} id="assistant-thinking" class="flex justify-start">
            <div class="bg-white border border-slate-200 rounded-2xl rounded-bl-md px-3 py-2 text-slate-500 flex items-center gap-2">
              <span class="flex gap-0.5" aria-hidden="true">
                <span class="w-1.5 h-1.5 rounded-full bg-slate-400 animate-bounce"></span>
                <span class="w-1.5 h-1.5 rounded-full bg-slate-400 animate-bounce [animation-delay:150ms]">
                </span>
                <span class="w-1.5 h-1.5 rounded-full bg-slate-400 animate-bounce [animation-delay:300ms]">
                </span>
              </span>
              Analisando seus dados…
            </div>
          </div>

          <.error_notice :if={@error} reason={@error} />
        </div>

        <footer class="border-t border-slate-200 p-3 shrink-0">
          <div
            :if={not @enabled}
            class="flex items-start gap-2 bg-slate-100 text-slate-600 rounded-xl px-3 py-2 text-xs"
          >
            <.icon name="hero-power" class="size-4 shrink-0" />
            O assistente está desligado: defina ANTHROPIC_API_KEY no .env e reinicie o app.
          </div>

          <form
            :if={@enabled}
            id="assistant-form"
            phx-submit="send"
            phx-change="draft"
            class="flex items-end gap-2"
          >
            <input type="hidden" name="location" value="" data-assistant-location />
            <textarea
              name="message"
              rows="2"
              phx-debounce="300"
              data-assistant-input
              placeholder="Pergunte algo sobre suas finanças…"
              class="flex-1 resize-none rounded-xl border border-slate-300 focus:border-blue-500 focus:ring-blue-500 px-3 py-2 text-sm"
            >{@draft}</textarea>
            <button
              type="submit"
              disabled={@pending}
              aria-label="Enviar"
              class="h-10 w-10 shrink-0 rounded-xl bg-blue-600 hover:bg-blue-700 disabled:bg-slate-300 text-white flex items-center justify-center transition"
            >
              <.icon name="hero-paper-airplane" class="size-4" />
            </button>
          </form>
          <p :if={@enabled} class="text-[10px] text-slate-400 mt-1">
            Enter envia · Shift+Enter quebra linha
          </p>
        </footer>
      </aside>
    </div>
    """
  end
end
