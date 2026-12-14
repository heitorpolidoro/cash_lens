defmodule CashLensWeb.ImportLive.MercadoLivreCard do
  @moduledoc """
  The Mercado Livre card of `/imports` (CL-92): starts a
  `CashLens.MercadoLivre.Runner` run, shows the scraper's output as it streams,
  when it waits for the login, and the import summary or the failure.

  Only renders: `CashLensWeb.ImportLive.Index` owns the events
  (`"ml_start"`, `"ml_dismiss_refused"`) and the
  `{:mercado_livre, event}` messages that drive the `@ml_*` assigns.
  """
  use CashLensWeb, :html

  @badges %{
    awaiting_login: %{
      label: "Aguardando login",
      class: "bg-amber-100 text-amber-800 border-amber-300"
    },
    scraping: %{label: "Extraindo...", class: "bg-blue-100 text-blue-800 border-blue-300"},
    done: %{label: "Concluído", class: "bg-emerald-100 text-emerald-800 border-emerald-300"},
    failed: %{label: "Erro", class: "bg-red-100 text-red-800 border-red-300"}
  }

  @doc "Whether a run is in flight for the `status` the screen holds."
  def running?(status), do: status in [:scraping, :awaiting_login]

  @doc "The failure a finished run's `{:error, reason}` is described with."
  def error_message({:exit_status, status}),
    do:
      "O scraper do Mercado Livre encerrou com falha (código de saída #{status}). " <>
        "Nenhuma importação foi executada."

  def error_message(reason) when reason in [:invalid_json, :invalid_format],
    do: "O arquivo gerado pelo scraper não é uma lista de pedidos JSON."

  def error_message(:command_not_found),
    do: "Não foi possível iniciar o scraper: o comando não foi encontrado nesta máquina."

  def error_message(reason) when reason in [:spawn_failed, :not_started],
    do: "Não foi possível iniciar o scraper."

  def error_message(:unexpected), do: "Erro inesperado ao importar os pedidos do Mercado Livre."

  def error_message(reason) when is_atom(reason),
    do: "Não foi possível ler o arquivo de pedidos: #{:file.format_error(reason)}"

  attr :status, :atom, required: true
  attr :lines, :any, required: true, doc: "the `@streams.ml_lines` stream"
  attr :line_count, :integer, required: true
  attr :result, :map, default: nil
  attr :error, :string, default: nil
  attr :refused, :boolean, default: false

  def card(assigns) do
    assigns = assign(assigns, :badge, Map.get(@badges, assigns.status))

    ~H"""
    <section id="mercado-livre-card" class="card bg-base-100 shadow-sm border border-base-300">
      <div class="card-body p-5 gap-4">
        <div class="flex flex-col sm:flex-row sm:items-center justify-between gap-3">
          <div>
            <div class="flex items-center gap-2">
              <h2 class="text-sm font-black uppercase tracking-wider opacity-70">
                Pedidos do Mercado Livre
              </h2>
              <span
                :if={@badge}
                id="ml-status-badge"
                class={[
                  "px-2 py-0.5 rounded-full border text-[10px] font-black uppercase",
                  @badge.class
                ]}
              >
                {@badge.label}
              </span>
            </div>
            <p class="text-xs opacity-60 mt-1">
              Executa o scraper Playwright na máquina do servidor (abre uma janela visível do
              Chromium) e importa os pedidos na conta <span class="font-semibold">Mercado Livre</span>
              do usuário logado.
            </p>
          </div>
          <button
            id="ml-start-button"
            type="button"
            phx-click="ml_start"
            class="btn btn-primary btn-sm rounded-xl gap-2 shrink-0"
          >
            <.icon name="hero-arrow-path" class="size-4" />
            {if running?(@status),
              do: "Atualização em andamento",
              else: "Atualizar pedidos do Mercado Livre"}
          </button>
        </div>

        <div
          :if={@refused}
          id="ml-refused"
          class="alert alert-warning rounded-xl text-xs flex items-center justify-between gap-3"
        >
          <span class="flex items-center gap-2 font-bold">
            <.icon name="hero-exclamation-triangle" class="size-4 shrink-0" />
            Já existe uma atualização do Mercado Livre em andamento para a sua conta.
          </span>
          <button
            id="ml-dismiss-refused"
            type="button"
            phx-click="ml_dismiss_refused"
            class="text-[11px] font-bold underline"
          >
            Fechar
          </button>
        </div>

        <div
          :if={@status == :awaiting_login}
          id="ml-login-prompt"
          class="rounded-xl border border-amber-300 bg-amber-50 p-4 space-y-0.5"
        >
          <p class="text-xs font-black uppercase tracking-wider text-amber-800">
            Login necessário
          </p>
          <p class="text-xs text-amber-900">
            O navegador Chromium foi aberto na máquina do servidor. Faça login no Mercado Livre
            nessa janela: a extração começa sozinha assim que a lista de compras carregar.
          </p>
        </div>

        <div
          :if={@status == :done && @result}
          id="ml-result"
          class="rounded-xl border border-emerald-200 bg-emerald-50 p-4 space-y-2"
        >
          <div class="flex flex-wrap items-center justify-between gap-2">
            <p class="text-xs font-black uppercase tracking-wider text-emerald-800">
              Importação concluída · Conta: Mercado Livre{if @result.account_created,
                do: " (criada)"}
            </p>
            <span class="text-xs font-bold text-emerald-700">
              ✓ {@result.imported} importados, {@result.existing} já existiam, {@result.skipped} ignorados (sem valor ou data)
            </span>
          </div>
          <div class="grid grid-cols-3 gap-3 pt-1">
            <.count id="ml-result-imported" label="Importados" value={@result.imported} />
            <.count id="ml-result-existing" label="Já existiam" value={@result.existing} />
            <.count id="ml-result-skipped" label="Ignorados" value={@result.skipped} />
          </div>
        </div>

        <div
          :if={@status == :failed && @error}
          id="ml-error"
          class="rounded-xl border border-red-200 bg-red-50 p-4 flex items-start gap-3"
        >
          <.icon name="hero-x-circle" class="size-5 text-red-600 shrink-0" />
          <div class="space-y-1">
            <p class="text-xs font-bold text-red-800">{@error}</p>
            <p class="text-[11px] text-red-700">
              Verifique as linhas de saída abaixo e tente novamente.
            </p>
          </div>
        </div>

        <div :if={@line_count > 0} class="space-y-1.5">
          <div class="flex items-center justify-between text-[11px] font-bold opacity-50">
            <span>Progresso do scraper</span>
            <span id="ml-line-count">{@line_count} linhas</span>
          </div>
          <div class="relative">
            <div
              id="ml-progress-log"
              phx-update="stream"
              phx-hook="StickToBottom"
              data-scroll-button="ml-scroll-to-end"
              class="bg-slate-900 text-slate-100 rounded-xl p-4 text-xs font-mono max-h-56 overflow-y-auto whitespace-pre-wrap"
            >
              <div :for={{dom_id, line} <- @lines} id={dom_id}>{line.text}</div>
            </div>
            <button
              id="ml-scroll-to-end"
              type="button"
              hidden
              phx-mounted={JS.ignore_attributes(["hidden"])}
              aria-label="Ir para a última linha"
              class="absolute bottom-3 right-4 flex items-center gap-1 rounded-full bg-slate-700/90 hover:bg-slate-600 text-slate-100 text-[11px] font-bold px-3 py-1 shadow"
            >
              <.icon name="hero-arrow-down" class="size-3" /> Ir para a última linha
            </button>
          </div>
        </div>
      </div>
    </section>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :integer, required: true

  defp count(assigns) do
    ~H"""
    <div class="rounded-lg bg-white/80 border border-emerald-200 px-3 py-2">
      <div class="text-[10px] font-black uppercase opacity-60">{@label}</div>
      <div id={@id} class="text-xl font-black">{@value}</div>
    </div>
    """
  end
end
