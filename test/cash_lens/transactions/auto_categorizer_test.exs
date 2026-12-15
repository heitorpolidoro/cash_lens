defmodule CashLens.Transactions.AutoCategorizerTest do
  use CashLens.DataCase, async: false

  defp user, do: CashLens.Repo.get!(CashLens.Users.User, CashLens.Repo.current_user_id())
  alias CashLens.Transactions.AutoCategorizer
  import CashLens.CategoriesFixtures

  describe "categorize/1" do
    test "matches category by keywords" do
      category = category_fixture(%{name: "Food", keywords: "IFOOD,RESTAURANT,MARKET"})

      params = %{description: "IFOOD * LUNCH"}
      result = AutoCategorizer.categorize(user(), params)

      assert result.category_id == category.id
    end

    test "marks as pending reimbursement if category is default_reimbursable" do
      category =
        category_fixture(%{
          name: "Health",
          keywords: "PHARMACY",
          default_reimbursable: true
        })

      params = %{description: "PHARMACY EXPENDITURE"}
      result = AutoCategorizer.categorize(user(), params)

      assert result.category_id == category.id
      assert result.reimbursement_status == "pending"
    end

    test "returns original params if no match" do
      params = %{description: "UNKNOWN STORE"}
      result = AutoCategorizer.categorize(user(), params)

      assert result == params
      assert is_nil(Map.get(result, :category_id))
    end

    test "handles multiple keywords and formats" do
      category = category_fixture(%{name: "Fuel", keywords: "POSTO,GAS,FUEL"})

      # Test lowercase description match
      params = %{description: "posto de gasolina"}
      result = AutoCategorizer.categorize(user(), params)
      assert result.category_id == category.id
    end

    test "assign_category_by_slug returns original params if category not found" do
      # We don't create any category here
      _params = %{description: "RANDOM"}
      # Triggering check_special_rules with a string that matches but has no category in DB
      params_with_transfer_desc = %{description: "BB MM OURO"}
      result = AutoCategorizer.categorize(user(), params_with_transfer_desc)
      assert result == params_with_transfer_desc
    end

    test "assigns transfer category when a transfer rule matches description" do
      import CashLens.AccountsFixtures
      transfer_category = category_fixture(%{name: "Transfer", slug: "transfer"})
      source = account_fixture()
      dest = account_fixture()

      {:ok, _rule} =
        CashLens.Transactions.create_transfer_rule(user(), %{
          label: "Auto categorizer rule",
          description_patterns: ["pix test pattern"],
          source_account_id: source.id,
          destination_account_id: dest.id
        })

      params = %{description: "pix test pattern", account_id: source.id}
      result = AutoCategorizer.categorize(user(), params)

      assert result.category_id == transfer_category.id
    end

    test "assigns transfer category when a transfer rule matches description via substring" do
      import CashLens.AccountsFixtures
      transfer_category = category_fixture(%{name: "Transfer", slug: "transfer"})
      source = account_fixture()
      dest = account_fixture()

      {:ok, _rule} =
        CashLens.Transactions.create_transfer_rule(user(), %{
          label: "Auto categorizer rule",
          description_patterns: ["OUROCARD FACIL VISA"],
          source_account_id: source.id,
          destination_account_id: dest.id
        })

      params = %{description: "Pagto cartão crédito - OUROCARD FACIL VISA", account_id: source.id}
      result = AutoCategorizer.categorize(user(), params)

      assert result.category_id == transfer_category.id
    end

    test "matches category keywords with ^, $, and ^...$ anchors" do
      iof_start = category_fixture(%{name: "IOF Start", keywords: "^IOF"})
      iof_end = category_fixture(%{name: "IOF End", keywords: "TAXA$"})
      iof_exact = category_fixture(%{name: "IOF Exact", keywords: "^TARIFA MENSAL$"})

      assert AutoCategorizer.categorize(user(), %{description: "IOF - 12/11"}).category_id ==
               iof_start.id

      assert AutoCategorizer.categorize(user(), %{description: "  iof   diario "}).category_id ==
               iof_start.id

      refute Map.has_key?(
               AutoCategorizer.categorize(user(), %{description: "EmporioFlorDeYpe"}),
               :category_id
             )

      refute Map.has_key?(
               AutoCategorizer.categorize(user(), %{description: "TAXA IOF"}),
               :category_id
             )

      assert AutoCategorizer.categorize(user(), %{description: "COBRANCA TAXA"}).category_id ==
               iof_end.id

      refute Map.has_key?(
               AutoCategorizer.categorize(user(), %{description: "TAXA DE MANUTENCAO"}),
               :category_id
             )

      assert AutoCategorizer.categorize(user(), %{description: "  tarifa   mensal "}).category_id ==
               iof_exact.id

      refute Map.has_key?(
               AutoCategorizer.categorize(user(), %{description: "TARIFA MENSAL CONTA"}),
               :category_id
             )
    end

    test "treats punctuation in category keywords literally and ignores bare anchors" do
      pref = category_fixture(%{name: "Prefeitura", keywords: "PREF. SAO JOSE, ^, $, ^$"})

      assert AutoCategorizer.categorize(user(), %{description: "PAGTO PREF. SAO JOSE"}).category_id ==
               pref.id

      refute Map.has_key?(
               AutoCategorizer.categorize(user(), %{description: "PAGTO PREFX SAO JOSE"}),
               :category_id
             )

      refute Map.has_key?(
               AutoCategorizer.categorize(user(), %{description: "QUALQUER LOJA"}),
               :category_id
             )
    end

    test "matches transfer rules using ^, $, ^...$ anchors and literal . and %" do
      import CashLens.AccountsFixtures
      transfer_category = category_fixture(%{name: "Transfer", slug: "transfer"})
      source = account_fixture()
      dest = account_fixture()

      {:ok, _rule} =
        CashLens.Transactions.create_transfer_rule(user(), %{
          label: "Anchored transfer rule",
          description_patterns: [
            "^PAGTO CARTAO CREDITO",
            "OUROCARD VISA$",
            "^TED RESERVA$",
            "TAXA 10% PREF. SP"
          ],
          source_account_id: source.id,
          destination_account_id: dest.id
        })

      assert AutoCategorizer.categorize(user(), %{
               description: "  pagto   cartao credito - BB",
               account_id: source.id
             }).category_id == transfer_category.id

      refute Map.has_key?(
               AutoCategorizer.categorize(user(), %{
                 description: "ESTORNO PAGTO CARTAO CREDITO",
                 account_id: source.id
               }),
               :category_id
             )

      assert AutoCategorizer.categorize(user(), %{
               description: "Fatura OUROCARD VISA",
               account_id: source.id
             }).category_id == transfer_category.id

      refute Map.has_key?(
               AutoCategorizer.categorize(user(), %{
                 description: "OUROCARD VISA ANUIDADE",
                 account_id: source.id
               }),
               :category_id
             )

      assert AutoCategorizer.categorize(user(), %{
               description: "  ted   reserva ",
               account_id: source.id
             }).category_id == transfer_category.id

      refute Map.has_key?(
               AutoCategorizer.categorize(user(), %{
                 description: "TED RESERVA EXTRA",
                 account_id: source.id
               }),
               :category_id
             )

      assert AutoCategorizer.categorize(user(), %{
               description: "ENVIO TAXA 10% PREF. SP",
               account_id: source.id
             }).category_id == transfer_category.id

      refute Map.has_key?(
               AutoCategorizer.categorize(user(), %{
                 description: "ENVIO TAXA 100 PREFX SP",
                 account_id: source.id
               }),
               :category_id
             )
    end
  end
end
