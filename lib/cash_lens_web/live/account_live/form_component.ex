defmodule CashLensWeb.AccountLive.FormComponent do
  @moduledoc """
  The account settings form, rendered as a modal overlaid on `/accounts` for
  both `/accounts/new` and `/accounts/:id/edit` (CL-15).

  The colour presets are the institutional colours of the banks this app is
  used with: clicking one only writes the hex into the `color` field, so the
  user is still free to type any other value.

  The icon is a plain URL string (never an upload): the circular preview next
  to the field reacts to the regular `phx-change` validate cycle, so it follows
  whatever the user types without any extra event.
  """

  use CashLensWeb, :live_component

  alias CashLens.Accounting
  alias CashLens.Accounts
  alias CashLens.Accounts.Account
  alias CashLens.ExchangeRates
  alias CashLens.Transactions.AmountInput

  # pt-BR money inputs, parsed before the cast (CL-114).
  @money_fields ["balance", "current_balance"]

  @parser_options [
    {"Bradesco (CSV)", "bradesco_csv"},
    {"Bradesco Cartão (PDF)", "bradesco_cartao_pdf"},
    {"Mercado Pago Cartão (PDF)", "mercadopago_cartao_pdf"},
    {"Banco do Brasil (CSV)", "bb_csv"},
    {"Mercado Pago (CSV)", "mercado_pago_csv"},
    {"Mercado Pago (PDF)", "mercado_pago_pdf"},
    {"Ourocard (OFX)", "ourocard_ofx"},
    {"Ourocard (TXT)", "ourocard_txt"},
    {"Sem Parar (PDF)", "sem_parar_pdf"},
    {"Tauste Cartão (PDF)", "tauste_cartao_pdf"},
    {"OFX Padrão", "standard_ofx"}
  ]

  @doc """
  The parser choices offered by the account form.

  Public so a test can assert this list stays in step with
  `CashLens.Parsers.AccountFile.valid_parsers/0`. A parser registered in the
  parsers layer but missing here cannot be selected for an account at all,
  which is how `mercado_pago_pdf` and `ourocard_txt` were both unreachable
  from the UI while being perfectly functional underneath.
  """
  def parser_options, do: @parser_options

  # The "Moeda" select (CL-112), one entry per `Account.supported_currencies/0`.
  @currency_options [
    {"BRL — Real (R$)", "BRL"},
    {"USD — Dólar americano (US$)", "USD"},
    {"EUR — Euro (€)", "EUR"}
  ]

  @doc "The currency choices offered by the account form, in `Account.supported_currencies/0` order."
  def currency_options, do: @currency_options

  @color_presets [
    {"Nubank", "#820ad1"},
    {"Itaú", "#ec7000"},
    {"Banco do Brasil", "#fae128"},
    {"Mercado Pago", "#009ee3"},
    {"Inter", "#ff7a00"},
    {"Bradesco", "#cc092f"},
    {"Santander", "#ec0000"},
    {"Caixa", "#0070af"},
    {"C6 Bank", "#242424"},
    {"Neutro", "#64748b"}
  ]

  @impl true
  def update(%{account: account, action: action} = assigns, socket) do
    current_balance = current_balance(assigns.current_user, account, action)

    {:ok,
     socket
     |> assign(assigns)
     |> assign(:parser_options, @parser_options)
     |> assign(:currency_options, @currency_options)
     |> assign(
       :rate_details,
       ExchangeRates.rate_details_for(assigns.current_user, Account.supported_currencies())
     )
     |> assign(:color_presets, @color_presets)
     |> assign(:link_candidates, Accounts.link_candidates(assigns.current_user, account))
     |> assign(:current_balance_on_load, current_balance)
     |> assign(:form, to_form(Accounts.change_account(account, %{})))
     |> assign(:current_balance_value, current_balance)}
  end

  defp current_balance(_user, _account, :new), do: nil

  defp current_balance(user, account, :edit) do
    case Accounting.get_latest_balance_for_account(user, account.id) do
      nil -> account.balance
      balance -> balance.final_balance
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div
      id="account-form-modal"
      class="modal modal-open"
      phx-window-keydown="close_account_modal"
      phx-key="escape"
    >
      <div class="modal-box max-w-xl p-0 bg-base-100 border border-base-300 rounded-3xl shadow-2xl">
        <div class="px-6 py-4 border-b border-base-200 flex items-center justify-between bg-base-200/40">
          <div>
            <h3 class="text-sm font-black uppercase tracking-tighter">{modal_title(@action)}</h3>
            <p class="text-xs text-base-content/50">
              Dados da conta, identidade visual e regras de importação.
            </p>
          </div>
          <button
            id="account-form-modal-close"
            type="button"
            phx-click="close_account_modal"
            class="btn btn-sm btn-circle btn-ghost"
            aria-label="Fechar"
          >
            <.icon name="hero-x-mark" class="size-5" />
          </button>
        </div>

        <.form
          for={@form}
          id="account-form"
          phx-target={@myself}
          phx-change="validate"
          phx-submit="save"
          class="px-6 py-5 max-h-[70vh] overflow-y-auto"
        >
          <.input field={@form[:name]} type="text" label="Nome da Conta" />
          <.input field={@form[:bank]} type="text" label="Instituição / Banco" />

          <div class="mb-4">
            <span class="label-text font-bold">Cor do Card</span>
            <div class="flex flex-wrap gap-2 mt-2 mb-2">
              <button
                :for={{name, hex} <- @color_presets}
                type="button"
                title={name}
                aria-label={name}
                phx-click="pick_color"
                phx-value-color={hex}
                phx-target={@myself}
                class={[
                  "size-7 rounded-full border-2 transition",
                  if(@form[:color].value == hex,
                    do: "border-base-content scale-110",
                    else: "border-base-300"
                  )
                ]}
                style={"background-color: #{hex}"}
              >
              </button>
            </div>
            <.input field={@form[:color]} type="text" placeholder="#000000" />
          </div>

          <.input
            field={@form[:parser_type]}
            type="select"
            label="Extrator (Parser)"
            options={@parser_options}
            prompt="Selecione um extrator"
          />
          <p class="text-[10px] opacity-50 -mt-3 mb-4 px-1">
            Define como os arquivos de extrato/fatura desta conta são lidos na importação.
          </p>

          <div class="flex items-end gap-3 mb-1">
            <div
              id="account-icon-preview"
              class="size-11 shrink-0 mb-4 rounded-full border border-base-300 bg-base-200 flex items-center justify-center overflow-hidden"
            >
              <img
                :if={filled?(@form[:icon].value)}
                src={@form[:icon].value}
                alt="Prévia do ícone"
                class="w-full h-full object-cover"
              />
              <.icon :if={!filled?(@form[:icon].value)} name="hero-photo" class="size-5 opacity-20" />
            </div>
            <div class="flex-1">
              <.input field={@form[:icon]} type="text" label="Ícone da Conta (URL)" />
            </div>
          </div>
          <p class="text-[10px] opacity-50 mb-4 px-1">
            Opcional. Cole a URL da logo da instituição; a prévia é atualizada ao digitar.
          </p>

          <div id="account-currency-field">
            <.input
              field={@form[:currency]}
              type="select"
              label="Moeda"
              options={@currency_options}
            />
            <p
              id="account-currency-hint"
              class={[
                "text-[11px] -mt-3 mb-4 px-1",
                if(currency_missing_rate?(@form, @rate_details),
                  do: "text-warning font-semibold",
                  else: "opacity-60"
                )
              ]}
            >
              {currency_form_hint(
                form_currency(@form),
                Map.get(@rate_details, form_currency(@form))
              )}
            </p>
          </div>

          <.input
            field={@form[:balance]}
            type="money"
            label="Saldo Inicial (Base)"
            currency={form_currency(@form)}
          />

          <div :if={@action == :edit} class="mb-4">
            <.input
              field={@form[:current_balance]}
              type="money"
              label="Saldo Atual (Ajustar)"
              currency={form_currency(@form)}
              value={@current_balance_value}
              phx-debounce="blur"
            />
            <p class="text-[10px] opacity-50 px-1">
              Ajustar este valor irá alterar automaticamente o Saldo Inicial para corresponder.
            </p>
          </div>

          <div class="flex flex-wrap gap-6 py-2">
            <.input
              field={@form[:accepts_import]}
              type="checkbox"
              label="Aceita importação de extratos?"
            />
            <.input field={@form[:is_closed]} type="checkbox" label="Conta encerrada?" />
            <.input
              field={@form[:is_credit_card]}
              type="checkbox"
              label="Esta conta é um Cartão de Crédito"
            />
            <%!--
              A label, not an exclusion: the balance goes on counting in every
              total it already counts in, and in the forecast. It only moves
              the account to its own section of the list.
            --%>
            <.input
              :if={!credit_card?(@form)}
              field={@form[:is_investment]}
              type="checkbox"
              label="Esta conta é um investimento"
            />
          </div>

          <%!--
            Display-only grouping (CL-66): a linked account is listed under its
            main account with a summed row. The group name belongs to the main
            account, so it is only offered while this account is not linked.
          --%>
          <div :if={!credit_card?(@form)} id="account-link-fields" class="space-y-1">
            <.input
              field={@form[:linked_to_account_id]}
              type="select"
              label="Vincular à conta"
              options={link_options(@link_candidates)}
              prompt="Nenhuma"
            />
            <.input
              :if={blank?(@form[:linked_to_account_id].value)}
              field={@form[:group_name]}
              type="text"
              label="Nome do grupo"
            />
          </div>

          <div :if={credit_card?(@form)} class="space-y-2 border-t border-base-200 pt-4">
            <h4 class="text-xs font-black uppercase tracking-wider opacity-40">Ciclo de Fatura</h4>
            <div class="flex flex-wrap items-end gap-4">
              <.input
                field={@form[:closing_day]}
                type="number"
                label="Dia de fechamento"
                min="1"
                max="31"
              />
              <.input
                field={@form[:due_day]}
                type="number"
                label="Dia de vencimento"
                min="1"
                max="31"
              />
              <button
                type="button"
                class="btn btn-xs btn-outline mb-4"
                phx-click="estimate_cycle"
                phx-target={@myself}
              >
                Estimar do histórico
              </button>
            </div>
          </div>

          <div class="flex flex-col sm:flex-row gap-3 pt-4 border-t border-base-200">
            <.button phx-disable-with="Salvando..." variant="primary" class="flex-1">
              Salvar Conta
            </.button>
            <button
              type="button"
              phx-click="close_account_modal"
              class="btn btn-ghost flex-1 rounded-2xl"
            >
              Cancelar
            </button>
          </div>
        </.form>
      </div>
      <div class="modal-backdrop bg-black/40 backdrop-blur-sm" phx-click="close_account_modal"></div>
    </div>
    """
  end

  defp modal_title(:new), do: "Nova Conta / Cartão"
  defp modal_title(:edit), do: "Editar Conta"

  defp link_options(accounts), do: Enum.map(accounts, &{&1.name, &1.id})

  defp blank?(value), do: value in [nil, ""]

  defp filled?(value), do: is_binary(value) and value != ""

  defp credit_card?(form), do: form[:is_credit_card].value in [true, "true"]

  # The currency the form currently holds (CL-113), BRL when none was picked.
  defp form_currency(form) do
    case form[:currency].value do
      currency when currency in [nil, ""] -> "BRL"
      currency -> currency
    end
  end

  defp currency_missing_rate?(form, rate_details) do
    currency = form_currency(form)
    currency != "BRL" and not Map.has_key?(rate_details, currency)
  end

  @impl true
  def handle_event("validate", %{"account" => account_params}, socket) do
    account_params = AmountInput.normalize_params(account_params, @money_fields)

    changeset =
      socket.assigns.account
      |> Accounts.change_account(account_params)
      |> Map.put(:action, :validate)

    {:noreply,
     socket
     |> assign(:form, to_form(changeset))
     |> assign(:current_balance_value, account_params["current_balance"])}
  end

  def handle_event("pick_color", %{"color" => color}, socket) do
    changeset = Ecto.Changeset.put_change(socket.assigns.form.source, :color, color)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  def handle_event("estimate_cycle", _params, socket) do
    account = socket.assigns.account

    if account.id do
      estimate = CashLens.CreditCards.estimate_cycle(account)

      changeset =
        socket.assigns.form.source
        |> Ecto.Changeset.put_change(:closing_day, estimate.closing_day)
        |> Ecto.Changeset.put_change(:due_day, estimate.due_day)

      {:noreply, assign(socket, :form, to_form(changeset))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("save", %{"account" => account_params}, socket) do
    params = AmountInput.normalize_params(account_params, @money_fields)
    save_account(socket, socket.assigns.action, params)
  end

  defp save_account(socket, :edit, account_params) do
    account = socket.assigns.account
    adjusted_params = adjust_initial_balance(socket, account_params)

    case Accounts.update_account(socket.assigns.current_user, account, adjusted_params) do
      {:ok, updated} ->
        maybe_rebuild_balances(socket.assigns.current_user, account, updated)
        balance_changed? = not Decimal.equal?(account.balance, updated.balance)
        send(self(), {:account_saved, updated, :edit, balance_changed?})
        {:noreply, socket}

      {:error, :not_found} ->
        {:noreply, put_flash(socket, :error, "Conta não encontrada.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  defp save_account(socket, :new, account_params) do
    case Accounts.create_account(socket.assigns.current_user, account_params) do
      {:ok, account} ->
        # Initialize the monthly balance record for the new account.
        Accounting.rebuild_account_balances(socket.assigns.current_user, account.id)
        send(self(), {:account_saved, account, :new, false})
        {:noreply, socket}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  # The user edits the *current* balance, but only the initial balance is
  # stored: the difference is applied to it so the chained balances land on the
  # number that was typed.
  defp adjust_initial_balance(socket, account_params) do
    with {:ok, new_current} <- AmountInput.parse(account_params["current_balance"]),
         original when not is_nil(original) <- socket.assigns.current_balance_on_load,
         false <- Decimal.equal?(new_current, original) do
      delta = Decimal.sub(new_current, original)
      original_initial = socket.assigns.account.balance || Decimal.new("0")

      Map.put(account_params, "balance", Decimal.add(original_initial, delta))
    else
      _ -> account_params
    end
  end

  defp maybe_rebuild_balances(user, previous, updated) do
    if not Decimal.equal?(previous.balance, updated.balance) or
         previous.is_closed != updated.is_closed do
      Accounting.rebuild_account_balances(user, updated.id)
    end
  end
end
