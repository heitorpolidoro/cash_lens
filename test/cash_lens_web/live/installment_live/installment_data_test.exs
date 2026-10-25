defmodule CashLensWeb.InstallmentLive.InstallmentDataTest do
  use CashLens.DataCase, async: true

  alias CashLens.Installments
  alias CashLens.Users.User
  alias CashLensWeb.InstallmentLive.InstallmentData

  @defaults %{type_filter: "all", status_filter: "active", query: ""}

  test "filters_from_params whitelists keys and values" do
    assert InstallmentData.filters_from_params(%{}) == @defaults

    assert InstallmentData.filters_from_params(%{
             "type" => "financing",
             "status" => "completed",
             "q" => "Caixa"
           }) == %{type_filter: "financing", status_filter: "completed", query: "Caixa"}

    for type <- ["all" | Installments.commitment_types()] do
      assert InstallmentData.filters_from_params(%{"type" => type}).type_filter == type
    end

    for status <- ~w(active completed all) do
      assert InstallmentData.filters_from_params(%{"status" => status}).status_filter == status
    end

    # A search is cut to 200 characters, and invalid UTF-8 never reaches the
    # case-insensitive match.
    long = String.duplicate("á", 250)
    assert InstallmentData.filters_from_params(%{"q" => long}).query == String.duplicate("á", 200)
    assert InstallmentData.filters_from_params(%{"q" => "ab" <> <<0xFF>>}).query == "ab�"

    for params <- [
          %{"type" => "bogus"},
          %{"type" => ["financing"]},
          %{"type" => "FINANCING"},
          %{"status" => "x"},
          %{"status" => %{"a" => "active"}},
          # `q[]=a`, which crashed the screen's search before.
          %{"q" => ["a"]},
          %{"q" => %{"a" => "b"}},
          %{"q" => 1},
          %{"foo" => "1", "page" => "2"},
          %{"type" => "bogus", "status" => "x", "q" => ["a"], "foo" => "1"}
        ] do
      assert InstallmentData.filters_from_params(params) == @defaults,
             "#{inspect(params)} should fall back to the defaults"
    end

    assert InstallmentData.filters_from_params(nil) == @defaults
  end

  test "load filters, sorts and counts the user's commitments", %{current_user_id: user_id} do
    user = Repo.get!(User, user_id)
    month = Installments.current_month()

    commitment = fn attrs ->
      {:ok, group} =
        Installments.create_installment_group(
          user,
          Map.merge(%{installments: 3, start_date: month, total_amount: "300.00"}, attrs)
        )

      group
    end

    commitment.(%{description_pattern: "CARTAO LONGO", installments: 12})
    commitment.(%{description_pattern: "CARTAO CURTO", installments: 2})

    commitment.(%{
      description_pattern: "FINANC CASA",
      commitment_type: "financing",
      institution: "Caixa",
      installments: 24
    })

    commitment.(%{
      description_pattern: "ACABOU",
      installments: 2,
      start_date: Installments.add_months(month, -5)
    })

    loaded = InstallmentData.load(user, @defaults)

    # Active only, by payoff month.
    assert Enum.map(loaded.commitments, & &1.description_pattern) ==
             ["CARTAO CURTO", "CARTAO LONGO", "FINANC CASA"]

    assert loaded.active_count == 3
    assert loaded.counts["credit_card"] == 2
    assert loaded.counts["financing"] == 1
    assert loaded.reference_month == month
    assert length(loaded.projection) == 10

    financing = InstallmentData.load(user, %{@defaults | type_filter: "financing"})
    assert [%{commitment_type: "financing"} = group] = financing.commitments
    assert InstallmentData.progress_count(group) == group.elapsed_count

    # The search reads the institution too, ignoring case.
    by_institution = InstallmentData.load(user, %{@defaults | query: "caixa"})
    assert Enum.map(by_institution.commitments, & &1.description_pattern) == ["FINANC CASA"]

    finished = InstallmentData.load(user, %{@defaults | status_filter: "completed"})
    assert [%{description_pattern: "ACABOU"} = card] = finished.commitments
    assert InstallmentData.progress_count(card) == card.paid_count

    assert length(InstallmentData.load(user, %{@defaults | status_filter: "all"}).commitments) ==
             4
  end
end
