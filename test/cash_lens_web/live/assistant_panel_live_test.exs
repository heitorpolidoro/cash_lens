defmodule CashLensWeb.AssistantPanelLiveTest do
  # Not async: replies run in a task of their own, so the client mock is global
  # and the sandbox shared.
  use CashLensWeb.ConnCase, async: false

  import CashLens.UsersFixtures
  import ExUnit.CaptureLog
  import Mox
  import Phoenix.LiveViewTest

  alias CashLens.Assistant
  alias CashLens.Assistant.ClientMock
  alias CashLens.Assistant.Message
  alias CashLens.Repo
  alias CashLensWeb.AssistantPanelLive

  @thinking "Analisando seus dados"
  @generic "Algo deu errado ao falar com o assistente. Tente de novo."
  @disabled_notice "O assistente está desligado: defina ANTHROPIC_API_KEY no .env e reinicie o app."

  @errors [
    {:no_credits,
     "Os créditos da API do Claude acabaram. Recarregue em console.anthropic.com, em Billing.",
     false},
    {:rate_limited, "O assistente está ocupado, tente de novo em instantes.", true},
    {:unavailable, "O assistente está ocupado, tente de novo em instantes.", true},
    {:timeout, "O assistente demorou demais para responder. Tente de novo.", true},
    {:auth, "Chave da API inválida ou ausente. Confira ANTHROPIC_API_KEY.", false},
    {:max_iterations,
     "A análise ficou longa demais e foi interrompida. Tente reformular a pergunta.", true},
    {:invalid_request, @generic, true},
    {:storage_failed, @generic, true}
  ]

  setup :set_mox_global
  setup :verify_on_exit!

  setup do
    stub(ClientMock, :enabled?, fn -> true end)
    :ok
  end

  defp text_block(text), do: %{"type" => "text", "text" => text}

  defp final(text, stop_reason \\ "end_turn") do
    {:ok, %{"role" => "assistant", "content" => [text_block(text)], "stop_reason" => stop_reason}}
  end

  defp open_panel(conn) do
    {:ok, view, _html} = live_isolated(conn, AssistantPanelLive)
    render_click(element(view, "button[aria-label='Abrir assistente financeiro']"))
    view
  end

  defp submit(view, message, location \\ "/") do
    # The hook fills the hidden location field at submit time.
    view
    |> form("#assistant-form", %{message: message})
    |> render_submit(%{location: location})
  end

  # The reply reaches the LiveView through PubSub, after the test process has
  # moved on: poll the rendered panel instead of sleeping.
  defp eventually(view, fun, timeout \\ 2000) do
    html = render(view)

    cond do
      fun.(html) ->
        html

      timeout <= 0 ->
        flunk("condition never held; last render:\n" <> html)

      true ->
        Process.sleep(20)
        eventually(view, fun, timeout - 20)
    end
  end

  defp replied(view), do: eventually(view, &(not (&1 =~ @thinking)))

  # One create_message call that waits for `:go` before answering, so the test
  # can look at the panel while the request is in flight.
  defp expect_blocked_reply(reply) do
    test_pid = self()

    expect(ClientMock, :create_message, fn params, _opts ->
      send(test_pid, {:in_flight, self(), params})

      receive do
        :go -> reply
      end
    end)
  end

  defp only_conversation(user) do
    [conversation] = Assistant.list_conversations(user)
    conversation
  end

  test "the assistant button is on the dashboard and on live screens", %{conn: conn} do
    stub(ClientMock, :enabled?, fn -> false end)

    html = conn |> get(~p"/") |> html_response(200)
    assert html =~ ~s(id="assistant-panel")
    assert html =~ ~s(aria-label="Abrir assistente financeiro")

    {:ok, view, html} = live(conn, ~p"/transactions")
    assert html =~ ~s(id="assistant-panel")
    assert html =~ ~s(aria-label="Abrir assistente financeiro")
    assert %Phoenix.LiveViewTest.View{} = panel = find_live_child(view, "assistant-panel")
    assert has_element?(panel, "button[aria-label='Abrir assistente financeiro']")

    html = build_conn() |> get(~p"/privacy") |> html_response(200)
    refute html =~ ~s(id="assistant-panel")
    refute html =~ "Abrir assistente financeiro"
  end

  test "the button opens the panel and the close button closes it", %{conn: conn} do
    {:ok, view, html} = live_isolated(conn, AssistantPanelLive)
    refute html =~ ~s(data-open="true")

    html = render_click(element(view, "button[aria-label='Abrir assistente financeiro']"))
    assert html =~ ~s(data-open="true")
    assert html =~ "Assistente financeiro"
    assert html =~ "Nova conversa"

    html = render_click(element(view, "button[aria-label='Fechar assistente']"))
    assert html =~ ~s(data-open="false")
  end

  test "sending a message shows thinking and then the reply", %{conn: conn, user: user} do
    view = open_panel(conn)
    expect_blocked_reply(final("Setembro teve mais despesas.\nVeja abaixo."))

    html = submit(view, "  Por que setembro foi pior?  ", "/months/2026/9?compare=1")
    assert html =~ "Por que setembro foi pior?"
    assert html =~ @thinking
    assert has_element?(view, "button[aria-label='Enviar'][disabled]")
    assert has_element?(view, "textarea")
    assert_push_event(view, "assistant:sent", %{})

    assert_receive {:in_flight, task, params}, 2000
    assert %{"role" => "user", "content" => [typed, context]} = List.last(params["messages"])
    assert typed == text_block("Por que setembro foi pior?")
    assert context["text"] =~ "<tela_atual>"
    assert context["text"] =~ "/months/2026/9"
    assert context["text"] =~ "Tela: Fechamento do Mês (/months/2026/9)"

    send(task, :go)
    html = replied(view)

    # The single newline becomes a line break inside one paragraph.
    assert has_element?(view, "[data-role='assistant'] p", "Setembro teve mais despesas.")
    assert has_element?(view, "[data-role='assistant'] p > br")
    assert has_element?(view, "[data-role='assistant'] p", "Veja abaixo.")
    refute html =~ @thinking
    refute html =~ "tela_atual"
    refute has_element?(view, "button[aria-label='Enviar'][disabled]")

    conversation = only_conversation(user)
    assert html =~ ~s(data-conversation-id="#{conversation.id}")
  end

  test "a blank message is ignored", %{conn: conn, user: user} do
    view = open_panel(conn)
    expect(ClientMock, :create_message, 0, fn _, _ -> flunk("no request") end)

    html = submit(view, "   ")
    refute html =~ @thinking
    assert Assistant.list_conversations(user) == []
  end

  test "a second submit while a reply is pending is ignored", %{conn: conn, user: user} do
    view = open_panel(conn)
    expect_blocked_reply(final("Primeira resposta"))

    submit(view, "Primeira")
    assert_receive {:in_flight, task, _}, 2000

    html = render_hook(view, "send", %{"message" => "Segunda", "location" => "/"})
    refute html =~ "Segunda"

    send(task, :go)
    replied(view)

    assert [%Message{role: "user"}, %Message{role: "assistant"}] =
             Assistant.list_messages(user, only_conversation(user))
  end

  test "an unparseable location sends no screen context", %{conn: conn} do
    view = open_panel(conn)

    for location <- ["months/2026/9", "https://x.example/", String.duplicate("/a", 1100), nil] do
      expect_blocked_reply(final("ok"))
      render_hook(view, "send", %{"message" => "Oi", "location" => location})

      assert_receive {:in_flight, task, params}, 2000
      %{"content" => content} = List.last(params["messages"])
      refute Enum.any?(content, &(&1["text"] =~ "tela_atual"))

      send(task, :go)
      replied(view)
    end
  end

  test "each typed error shows its message and keeps the conversation", %{conn: conn} do
    view = open_panel(conn)

    expect(ClientMock, :create_message, fn _, _ -> final("Primeira resposta") end)
    submit(view, "Primeira pergunta")
    replied(view)

    for {{reason, text, retry?}, index} <- Enum.with_index(@errors) do
      expect(ClientMock, :create_message, fn _, _ -> {:error, reason} end)
      question = "Pergunta #{index}"
      submit(view, question)
      html = eventually(view, &(&1 =~ text))

      refute html =~ @thinking
      assert html =~ "Primeira pergunta"
      assert html =~ "Primeira resposta"
      assert html =~ question
      assert has_element?(view, "#assistant-error", text)
      assert has_element?(view, "textarea")
      refute html =~ "Exception"

      assert has_element?(view, "#assistant-error button", "Tentar de novo") == retry?,
             "#{reason}: retry button expected #{retry?}"
    end
  end

  test "retry re-runs without a duplicate user message", %{conn: conn, user: user} do
    view = open_panel(conn)

    expect(ClientMock, :create_message, fn _, _ -> {:error, :unavailable} end)
    submit(view, "Oi")
    eventually(view, &(&1 =~ "Tentar de novo"))

    expect_blocked_reply(final("Agora foi."))
    html = render_click(element(view, "#assistant-error button", "Tentar de novo"))
    assert html =~ @thinking
    refute html =~ "Tentar de novo"

    assert_receive {:in_flight, task, params}, 2000
    assert [%{"role" => "user"}] = params["messages"]
    send(task, :go)

    html = replied(view)
    assert html =~ "Agora foi."

    conversation = only_conversation(user)

    assert [%Message{role: "user"}, %Message{role: "assistant"}] =
             Assistant.list_messages(user, conversation)

    # Nothing left to retry: no request is sent.
    expect(ClientMock, :create_message, 0, fn _, _ -> flunk("no request") end)
    assert Assistant.retry(user, conversation) == {:error, :nothing_to_retry}
  end

  test "a crashing reply shows the generic error and clears thinking", %{conn: conn, user: user} do
    view = open_panel(conn)
    expect(ClientMock, :create_message, fn _, _ -> raise RuntimeError, "boom" end)

    log =
      capture_log(fn ->
        submit(view, "Oi")
        html = eventually(view, &(&1 =~ @generic))

        refute html =~ @thinking
        refute html =~ "boom"
        assert has_element?(view, "#assistant-error button", "Tentar de novo")
      end)

    # Logged by the core with the exception module only, never its message.
    assert log =~ "RuntimeError"
    refute log =~ "boom"
    assert Process.alive?(view.pid)

    conversation = only_conversation(user)
    assert Registry.lookup(CashLens.Assistant.Registry, conversation.id) == []

    {:ok, other, _html} = live_isolated(conn, AssistantPanelLive)
    html = render_hook(other, "restore", %{"conversation_id" => conversation.id, "open" => true})
    assert html =~ "Oi"
    refute html =~ @thinking
  end

  test "restore loads the stored conversation and ignores another user's", %{
    conn: conn,
    user: user
  } do
    {:ok, conversation} = Assistant.start_conversation(user)

    {:ok, _} =
      Assistant.append_message(user, conversation, %{role: "user", content: [text_block("Oi")]})

    {:ok, _} =
      Assistant.append_message(user, conversation, %{
        role: "assistant",
        content: [text_block("Olá, tudo certo.")],
        stop_reason: "end_turn"
      })

    {:ok, view, _html} = live_isolated(conn, AssistantPanelLive)
    html = render_hook(view, "restore", %{"conversation_id" => conversation.id, "open" => true})
    assert html =~ "Olá, tudo certo."
    assert html =~ ~s(data-open="true")
    assert html =~ ~s(data-conversation-id="#{conversation.id}")
    refute html =~ @thinking

    other = user_fixture(%{enabled: true})

    theirs =
      Repo.with_user(other.id, fn ->
        {:ok, theirs} = Assistant.start_conversation(other)

        {:ok, _} =
          Assistant.append_message(other, theirs, %{
            role: "user",
            content: [text_block("Segredo deles")]
          })

        theirs
      end)

    {:ok, view, _html} = live_isolated(conn, AssistantPanelLive)
    html = render_hook(view, "restore", %{"conversation_id" => theirs.id, "open" => true})
    refute html =~ "Segredo deles"
    assert html =~ "Pergunte sobre seus gastos, contas e previsão."
    refute html =~ "data-conversation-id=\"#{theirs.id}\""
    assert_push_event(view, "assistant:forget", %{})

    for bad <- ["not-a-uuid", Ecto.UUID.generate()] do
      {:ok, view, _html} = live_isolated(conn, AssistantPanelLive)
      html = render_hook(view, "restore", %{"conversation_id" => bad, "open" => false})
      assert html =~ ~s(data-open="false")
      assert_push_event(view, "assistant:forget", %{})
    end

    # No stored conversation: only the open state is restored.
    {:ok, view, _html} = live_isolated(conn, AssistantPanelLive)
    assert render_hook(view, "restore", %{"open" => true}) =~ ~s(data-open="true")
  end

  test "restore shows thinking while a reply is still running", %{conn: conn, user: user} do
    view = open_panel(conn)
    expect_blocked_reply(final("Chegou."))
    submit(view, "Oi")
    assert_receive {:in_flight, task, _}, 2000

    conversation = only_conversation(user)

    {:ok, reloaded, _html} = live_isolated(conn, AssistantPanelLive)

    html =
      render_hook(reloaded, "restore", %{"conversation_id" => conversation.id, "open" => true})

    assert html =~ @thinking
    assert has_element?(reloaded, "button[phx-click='new_conversation'][disabled]")

    send(task, :go)
    assert replied(reloaded) =~ "Chegou."
    assert replied(view) =~ "Chegou."
  end

  test "disabled assistant shows the notice and sends nothing", %{conn: conn, user: user} do
    stub(ClientMock, :enabled?, fn -> false end)
    expect(ClientMock, :create_message, 0, fn _, _ -> flunk("no request") end)

    view = open_panel(conn)
    html = render(view)

    assert html =~ @disabled_notice
    refute has_element?(view, "textarea")
    refute has_element?(view, "#assistant-form")
    assert has_element?(view, "button[aria-label='Abrir assistente financeiro']")

    render_hook(view, "send", %{"message" => "Oi", "location" => "/"})
    assert Assistant.list_conversations(user) == []
    refute render(view) =~ @thinking
  end

  test "a :disabled reply at send time shows the notice", %{conn: conn} do
    view = open_panel(conn)

    # Enabled at mount, disabled by the time the task asks.
    stub(ClientMock, :enabled?, fn -> false end)
    submit(view, "Oi")

    html = eventually(view, &(&1 =~ @disabled_notice))
    refute has_element?(view, "textarea")
    refute html =~ @generic
  end

  test "new conversation clears the panel", %{conn: conn, user: user} do
    view = open_panel(conn)

    expect(ClientMock, :create_message, fn _, _ -> final("Primeira resposta") end)
    submit(view, "Primeira")
    replied(view)

    html = render_click(element(view, "button", "Nova conversa"))
    refute html =~ "Primeira resposta"
    assert html =~ "Pergunte sobre seus gastos, contas e previsão."
    refute html =~ "data-conversation-id=\"#{only_conversation(user).id}\""

    expect(ClientMock, :create_message, fn _, _ -> final("Segunda resposta") end)
    submit(view, "Segunda")
    html = replied(view)

    assert html =~ "Segunda resposta"
    refute html =~ "Primeira resposta"
    assert length(Assistant.list_conversations(user)) == 2
  end

  test "new conversation is disabled and ignored while a reply is pending", %{
    conn: conn,
    user: user
  } do
    view = open_panel(conn)
    expect_blocked_reply(final("Resposta"))
    submit(view, "Oi")
    assert_receive {:in_flight, task, _}, 2000

    assert has_element?(view, "button[phx-click='new_conversation'][disabled]")
    assert render_hook(view, "new_conversation", %{}) =~ @thinking

    send(task, :go)
    assert replied(view) =~ "Resposta"
    assert [_] = Assistant.list_conversations(user)
  end

  test "tela_atual and tool messages are not shown", %{conn: conn, user: user} do
    {:ok, conversation} = Assistant.start_conversation(user)

    messages = [
      %{
        role: "user",
        content: [
          text_block("Quais contas?"),
          text_block("<tela_atual>\n/accounts\n</tela_atual>")
        ]
      },
      %{
        role: "assistant",
        content: [
          %{"type" => "tool_use", "id" => "toolu_1", "name" => "list_accounts", "input" => %{}}
        ],
        stop_reason: "tool_use"
      },
      %{
        role: "user",
        content: [
          %{"type" => "tool_result", "tool_use_id" => "toolu_1", "content" => ~s({"accounts":[]})}
        ]
      },
      %{
        role: "assistant",
        content: [text_block("Você tem"), text_block("<b>duas</b> contas.")],
        stop_reason: "max_tokens"
      }
    ]

    for attrs <- messages, do: {:ok, _} = Assistant.append_message(user, conversation, attrs)

    {:ok, view, _html} = live_isolated(conn, AssistantPanelLive)
    html = render_hook(view, "restore", %{"conversation_id" => conversation.id, "open" => true})

    assert html =~ "Quais contas?"
    assert html =~ "Você tem"
    assert html =~ "&lt;b&gt;duas&lt;/b&gt; contas."
    refute html =~ "<b>duas</b>"
    refute html =~ "tela_atual"
    refute html =~ "list_accounts"
    refute html =~ "toolu_1"
    refute html =~ "accounts&quot;"
    assert has_element?(view, "[data-role='user']", "Quais contas?")
    # The tool_result-only user message and the tool_use-only assistant
    # message leave no bubble.
    assert html |> String.split(~s(data-role="user")) |> length() == 2
    assert html |> String.split(~s(data-role="assistant")) |> length() == 2
    assert has_element?(view, "[data-role='assistant']", "Resposta incompleta")
  end

  test "the example questions fill the textarea", %{conn: conn} do
    view = open_panel(conn)
    example = "Onde posso economizar este mês?"

    html = render_click(element(view, "button", example))
    assert has_element?(view, "textarea", example)
    assert html =~ "Por que setembro foi pior que agosto?"
    assert html =~ "Vou ficar no negativo antes do salário?"

    render_change(element(view, "#assistant-form"), %{message: "Rascunho"})
    assert has_element?(view, "textarea", "Rascunho")
  end

  test "retry without an error is ignored", %{conn: conn} do
    expect(ClientMock, :create_message, 0, fn _, _ -> flunk("no request") end)
    view = open_panel(conn)
    refute render_hook(view, "retry", %{}) =~ @thinking
  end

  describe "Markdown" do
    @markdown "## Resumo\n\n**Mercado** foi o maior gasto.\n\n- um\n- dois"
    @assistant_markdown "[data-role='assistant'] .assistant-markdown"

    test "a user message stays plain text", %{conn: conn} do
      view = open_panel(conn)
      expect_blocked_reply(final("ok"))

      submit(view, "**x**")
      assert has_element?(view, "[data-role='user']", "**x**")
      refute has_element?(view, "[data-role='user'] strong")

      assert_receive {:in_flight, task, _}, 2000
      send(task, :go)
      replied(view)

      # Reloaded from the database, the user message is still plain text.
      assert has_element?(view, "[data-role='user'] p.whitespace-pre-wrap", "**x**")
      refute has_element?(view, "[data-role='user'] strong")
      refute has_element?(view, "[data-role='user'] .assistant-markdown")
    end

    test "a restored assistant message is rendered as Markdown", %{conn: conn, user: user} do
      {:ok, conversation} = Assistant.start_conversation(user)

      {:ok, _} =
        Assistant.append_message(user, conversation, %{role: "user", content: [text_block("Oi")]})

      {:ok, _} =
        Assistant.append_message(user, conversation, %{
          role: "assistant",
          content: [text_block(@markdown)],
          stop_reason: "end_turn"
        })

      {:ok, view, _html} = live_isolated(conn, AssistantPanelLive)
      html = render_hook(view, "restore", %{"conversation_id" => conversation.id, "open" => true})

      assert has_element?(view, "#{@assistant_markdown} h2", "Resumo")
      assert has_element?(view, "#{@assistant_markdown} strong", "Mercado")
      assert has_element?(view, "#{@assistant_markdown} ul li", "dois")
      refute html =~ "**Mercado**"
    end

    test "a new reply is rendered as Markdown", %{conn: conn} do
      view = open_panel(conn)
      expect(ClientMock, :create_message, fn _, _ -> final(@markdown) end)

      submit(view, "Resumo?")
      html = replied(view)

      assert has_element?(view, "#{@assistant_markdown} strong", "Mercado")
      assert has_element?(view, "#{@assistant_markdown} ul li", "um")
      refute html =~ "**Mercado**"
    end

    test "the assistant wrapper scrolls wide content horizontally", %{conn: conn} do
      view = open_panel(conn)
      table = "| a | b |\n|---|---|\n| #{String.duplicate("x", 200)} | 2 |"
      expect(ClientMock, :create_message, fn _, _ -> final(table) end)

      submit(view, "Tabela?")
      replied(view)

      assert has_element?(view, "[data-role='assistant'] .assistant-markdown.overflow-x-auto")
      assert has_element?(view, "#{@assistant_markdown} table td")
    end
  end

  test "a reply for another conversation is ignored", %{conn: conn} do
    view = open_panel(conn)
    send(view.pid, {:assistant_reply, Ecto.UUID.generate(), {:error, :auth}})
    refute render(view) =~ "Chave da API"
  end
end
