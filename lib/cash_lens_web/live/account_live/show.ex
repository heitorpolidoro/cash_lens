defmodule CashLensWeb.AccountLive.Show do
  use CashLensWeb, :live_view

  alias CashLens.Accounts
  alias CashLens.ExchangeRates

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Account {@account.name} <.currency_badge currency={@account.currency} />
      <:subtitle>Detalhes da sua conta bancária registrada no sistema.</:subtitle>
      <:actions>
        <.button navigate={~p"/accounts"}>
          <.icon name="hero-arrow-left" />
        </.button>
        <.button variant="primary" navigate={~p"/accounts/#{@account}/edit?return_to=show"}>
          <.icon name="hero-pencil-square" /> Editar conta
        </.button>
      </:actions>
    </.header>

    <.list>
      <:item title="Nome">{@account.name}</:item>
      <:item title="Banco">{@account.bank}</:item>
      <:item title="Saldo">
        <div id="account-balance">
          <span class="font-mono font-bold">
            {format_currency(@account.balance, @account.currency)}
          </span>
          <.currency_caption
            amount={@account.balance}
            currency={@account.currency}
            rates={@rate_details}
          />
        </div>
      </:item>
      <:item title="Moeda"><span id="account-currency">{@account.currency}</span></:item>
      <:item title="Cor">{@account.color}</:item>
      <:item title="Ícone">{@account.icon}</:item>
    </.list>
    """
  end

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Detalhes da Conta")
     |> assign_account(id)
     # Same reason as the statement screen: a transaction typed from an
     # account's own page belongs to that account.
     |> assign(:new_transaction_account_id, id)}
  end

  # Another user's account is indistinguishable from a missing one: back to the
  # list, never rendering its data.
  defp assign_account(socket, id) do
    user = socket.assigns.current_user
    account = Accounts.get_account!(user, id)

    # The BRL equivalent and rate under a foreign balance (CL-113); no query
    # for a BRL account.
    socket
    |> assign(:account, account)
    |> assign(:rate_details, ExchangeRates.rate_details_for(user, [account.currency]))
  rescue
    Ecto.NoResultsError ->
      socket
      |> put_flash(:error, "Conta não encontrada.")
      |> push_navigate(to: ~p"/accounts")
  end
end
