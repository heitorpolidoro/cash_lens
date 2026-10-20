defmodule CashLensWeb.BankruptcyCardTest do
  use CashLensWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias CashLensWeb.BankruptcyCard

  @today ~D[2026-10-09]

  defp render_band(zero_date, opts \\ []) do
    trough = Keyword.get(opts, :trough, false)
    sigma = Keyword.get(opts, :sigma, Decimal.new("100.00"))

    render_component(&BankruptcyCard.bankruptcy_card/1,
      bankruptcy: BankruptcyCard.status(zero_date, @today),
      trough: trough,
      volatility: %{sigma: sigma, months: 6},
      final_balance: Decimal.new("5000.00")
    )
  end

  # The scale only exists if every band is a different card. Asserting the fill
  # of one band says nothing about the other three being painted at all --
  # which is how three of them sat white while the code looked finished.
  describe "the whole card carries the severity" do
    test "safe is green" do
      html = render_band(nil)
      assert html =~ "bg-success/10"
      assert html =~ "border-success/40"
      refute html =~ "bg-warning"
      refute html =~ "bg-error"
    end

    test "distant is amber" do
      html = render_band(Date.add(@today, 200))
      assert html =~ "bg-warning/15"
      assert html =~ "border-warning/50"
      refute html =~ "bg-error"
    end

    test "near is a stronger amber, not the same tint as distant" do
      html = render_band(Date.add(@today, 90))
      assert html =~ "bg-warning/75"
      assert html =~ ~s(border-warning")
      refute html =~ "bg-warning/15"
    end

    test "critical stays a solid red" do
      html = render_band(Date.add(@today, 30))
      assert html =~ "bg-error border-error text-error-content"
    end
  end

  # Ink on its own tint is the failure the scale invites: amber on amber, red
  # on red. The theme has no darker amber -- `warning-content` is the near-white
  # for a solid fill -- so the tinted bands drop the hue entirely.
  describe "the figure and the badge stay legible on the tint" do
    test "no tinted band writes the figure in its own hue" do
      for zero_date <- [nil, Date.add(@today, 200), Date.add(@today, 90)] do
        html = render_band(zero_date)
        refute html =~ ~s(text-warning")
        refute html =~ ~s(text-error")
        assert html =~ "text-base-content"
      end
    end

    test "near's badge is not amber on amber" do
      html = render_band(Date.add(@today, 90))
      assert html =~ "badge-neutral"
      refute html =~ "badge-warning"
    end

    test "critical writes its figure in the ink meant for a solid fill" do
      html = render_band(Date.add(@today, 30))
      assert html =~ "text-error-content"
      refute html =~ "text-base-content"
    end
  end

  describe "the salary shortfall line" do
    defp render_shortfall(zero_date, shortfall, salary_marked?) do
      render_component(&BankruptcyCard.bankruptcy_card/1,
        bankruptcy: BankruptcyCard.status(zero_date, @today),
        trough: false,
        volatility: nil,
        final_balance: Decimal.new("5000.00"),
        shortfall: shortfall,
        salary_marked?: salary_marked?
      )
    end

    test "shows the amount and the salary date" do
      shortfall = %{
        amount: Decimal.new("1234.56"),
        salary_date: ~D[2026-11-05],
        low_date: ~D[2026-11-03]
      }

      html = render_shortfall(Date.add(@today, 30), shortfall, true)
      assert html =~ ~s(data-role="salary-shortfall")
      assert html =~ "Faltam"
      assert html =~ "1.234,56"
      assert html =~ "para chegar ao salário de 05/11"
      refute html =~ "salary-hint"
    end

    test "an exactly-zero worst balance never prints a zero amount" do
      shortfall = %{amount: Decimal.new("0"), salary_date: ~D[2026-11-05], low_date: @today}
      html = render_shortfall(Date.add(@today, 30), shortfall, true)
      assert html =~ "Saldo chega a zero antes do salário de 05/11"
      refute html =~ "Faltam"
      refute html =~ "0,00"
    end

    test "hints at marking the salary when none is marked" do
      html = render_shortfall(Date.add(@today, 30), nil, false)
      assert html =~ ~s(data-role="salary-hint")
      assert html =~ "Marque o salário principal para ver quanto falta"
      refute html =~ "salary-shortfall"
    end

    test "adds nothing when a salary is marked but none follows the bankruptcy" do
      html = render_shortfall(Date.add(@today, 30), nil, true)
      refute html =~ "salary-hint"
      refute html =~ "salary-shortfall"
    end

    test "leaves the card unchanged without a bankruptcy date" do
      html = render_shortfall(nil, nil, false)
      refute html =~ "salary-hint"
      refute html =~ "salary-shortfall"
    end

    test "assigns_from derives the same shortfall assigns for both screens" do
      today = Date.utc_today()

      projection = %{
        starting_balance: Decimal.new("100.00"),
        zero_date: Date.add(today, 2),
        occurrences: [
          %{
            date: Date.add(today, 2),
            item: %{amount: Decimal.new("-150.00"), is_salary: false},
            balance_after: Decimal.new("-50.00")
          },
          %{
            date: Date.add(today, 5),
            item: %{amount: Decimal.new("900.00"), is_salary: true},
            balance_after: Decimal.new("850.00")
          }
        ]
      }

      user = %CashLens.Users.User{id: Ecto.UUID.generate()}

      assigns = BankruptcyCard.assigns_from(user, projection, 365)
      assert assigns.salary_marked?
      assert Decimal.equal?(assigns.shortfall.amount, "50.00")
      assert assigns.shortfall.salary_date == Date.add(today, 5)

      without_salary = %{projection | occurrences: [hd(projection.occurrences)]}
      none = BankruptcyCard.assigns_from(user, without_salary, 365)
      refute none.salary_marked?
      assert none.shortfall == nil
    end
  end

  describe "a fragile projection is not a safe one" do
    test "a thin trough paints the card amber although nothing crosses zero" do
      html =
        render_band(nil,
          trough: %{balance: Decimal.new("50.00"), date: ~D[2026-12-02]},
          sigma: Decimal.new("900.00")
        )

      assert html =~ "bg-warning/15"
      refute html =~ "bg-success/10"
      assert html =~ "Pode zerar"
      # The warning rode in amber ink, which is now the colour behind it.
      refute html =~ "text-warning"
    end

    test "a trough wider than the monthly swing leaves the card green" do
      html =
        render_band(nil,
          trough: %{balance: Decimal.new("9000.00"), date: ~D[2026-12-02]},
          sigma: Decimal.new("900.00")
        )

      assert html =~ "bg-success/10"
      assert html =~ "Seguro"
      refute html =~ "Pode zerar"
    end
  end
end
