defmodule CashLens.Transactions.PatternMatcherTest do
  use ExUnit.Case, async: true

  alias CashLens.Transactions.PatternMatcher

  describe "normalize_description/1" do
    test "handles nil and blank strings" do
      assert PatternMatcher.normalize_description(nil) == ""
      assert PatternMatcher.normalize_description("") == ""
      assert PatternMatcher.normalize_description("   \t\n  ") == ""
    end

    test "upcases, collapses unicode whitespace runs, and trims" do
      assert PatternMatcher.normalize_description("  iof   diario\t12/11 \n ") ==
               "IOF DIARIO 12/11"

      assert PatternMatcher.normalize_description("pagto\u00A0\u00A0cartão") == "PAGTO CARTÃO"
    end
  end

  describe "parse/1" do
    test "parses all four anchor modes" do
      assert PatternMatcher.parse("IOF") == %{body: "IOF", starts?: false, ends?: false}
      assert PatternMatcher.parse("^IOF") == %{body: "IOF", starts?: true, ends?: false}
      assert PatternMatcher.parse("IOF$") == %{body: "IOF", starts?: false, ends?: true}
      assert PatternMatcher.parse("^IOF$") == %{body: "IOF", starts?: true, ends?: true}
    end

    test "normalizes case and internal/adjacent whitespace around anchors" do
      assert PatternMatcher.parse("  ^  iof   adicional  ") ==
               %{body: "IOF ADICIONAL", starts?: true, ends?: false}

      assert PatternMatcher.parse("  iof   adicional  $ ") ==
               %{body: "IOF ADICIONAL", starts?: false, ends?: true}

      assert PatternMatcher.parse(" ^ iof $ ") ==
               %{body: "IOF", starts?: true, ends?: true}
    end

    test "strips at most one leading ^ and at most one trailing $" do
      assert PatternMatcher.parse("^^IOF$$") == %{body: "^IOF$", starts?: true, ends?: true}
    end

    test "handles nil and degenerate empty/bare-anchor patterns" do
      assert PatternMatcher.parse(nil) == %{body: "", starts?: false, ends?: false}
      assert PatternMatcher.parse("") == %{body: "", starts?: false, ends?: false}
      assert PatternMatcher.parse("   ") == %{body: "", starts?: false, ends?: false}
      assert PatternMatcher.parse("^") == %{body: "", starts?: true, ends?: false}
      assert PatternMatcher.parse("$") == %{body: "", starts?: false, ends?: true}
      assert PatternMatcher.parse("^$") == %{body: "", starts?: true, ends?: true}
      assert PatternMatcher.parse(" ^   $ ") == %{body: "", starts?: true, ends?: true}
    end
  end

  describe "match?/2" do
    test "unanchored patterns match substrings case-insensitively" do
      assert PatternMatcher.match?("EmporioFlorDeYpe", "IOF")
      assert PatternMatcher.match?("PAG*ALEX HAIR STUDIO", "alex   hair")
      refute PatternMatcher.match?("SUPERMERCADO EXTRA", "IOF")
    end

    test "^X matches only descriptions starting with X" do
      assert PatternMatcher.match?("IOF - 12/11", "^IOF")
      assert PatternMatcher.match?("  iof   adicional ", "^IOF")
      assert PatternMatcher.match?("IOF ADICIONAL", "^ iof")
      refute PatternMatcher.match?("EmporioFlorDeYpe", "^IOF")
      refute PatternMatcher.match?("TAXA IOF", "^IOF")
    end

    test "X$ matches only descriptions ending with X" do
      assert PatternMatcher.match?("TAXA IOF", "IOF$")
      assert PatternMatcher.match?("  taxa   iof  ", "iof $")
      refute PatternMatcher.match?("IOF - 12/11", "IOF$")
      refute PatternMatcher.match?("EmporioFlorDeYpe", "IOF$")
    end

    test "^X$ matches only exact normalized descriptions" do
      assert PatternMatcher.match?("IOF", "^IOF$")
      assert PatternMatcher.match?("  iof  ", "^IOF$")
      assert PatternMatcher.match?("  iof   diario ", "^iof diario$")
      refute PatternMatcher.match?("IOF ADICIONAL", "^IOF$")
      refute PatternMatcher.match?("TAXA IOF", "^IOF$")
    end

    test "treats regex and SQL metacharacters and mid-string ^/$ literally" do
      assert PatternMatcher.match?("PAGTO PREF. SAO JOSE", "PREF. SAO JOSE")
      refute PatternMatcher.match?("PAGTO PREFX SAO JOSE", "PREF. SAO JOSE")

      assert PatternMatcher.match?("PAG*ALEX HAIR", "PAG*ALEX")
      refute PatternMatcher.match?("PAGGGALEX HAIR", "PAG*ALEX")

      assert PatternMatcher.match?("DESCONTO 10% LOJA", "10%")
      refute PatternMatcher.match?("DESCONTO 100 LOJA", "10%")

      assert PatternMatcher.match?("PIX_TESTE", "PIX_TESTE")
      refute PatternMatcher.match?("PIXATESTE", "PIX_TESTE")

      assert PatternMatcher.match?("A+B?(C)[D]\\E", "A+B?(C)[D]\\E")
      assert PatternMatcher.match?("CREDITO R$ 100", "R$ 100")
      assert PatternMatcher.match?("VALOR A^B", "A^B")
    end

    test "degenerate empty and bare-anchor patterns never match" do
      for description <- ["", "   ", "IOF", nil],
          pattern <- [nil, "", "   ", "^", "$", "^$", " ^  $ "] do
        refute PatternMatcher.match?(description, pattern)
      end
    end
  end

  describe "matches_any?/2" do
    test "returns true when any pattern matches and false otherwise" do
      patterns = ["^PAGTO CARTAO CREDITO", "OUROCARD VISA$"]

      assert PatternMatcher.matches_any?("Pagto Cartao Credito - BB", patterns)
      assert PatternMatcher.matches_any?("Fatura OUROCARD VISA", patterns)
      refute PatternMatcher.matches_any?("ESTORNO PAGTO CARTAO CREDITO", patterns)
      refute PatternMatcher.matches_any?("OUROCARD VISA ANUIDADE", patterns)
      refute PatternMatcher.matches_any?("ANYTHING", [])
      refute PatternMatcher.matches_any?("ANYTHING", nil)
    end
  end

  describe "shadows?/2" do
    test "unanchored pattern shadows any pattern whose body contains it" do
      assert PatternMatcher.shadows?("HAIR", "ALEX HAIR")
      assert PatternMatcher.shadows?("IOF", "^IOF")
      assert PatternMatcher.shadows?("IOF", "IOF$")
      assert PatternMatcher.shadows?("IOF", "^IOF$")
      assert PatternMatcher.shadows?("IOF", "^IOF ADICIONAL")
      assert PatternMatcher.shadows?("IOF", "EMPORIOFLOR")
      refute PatternMatcher.shadows?("ALEX HAIR", "HAIR")
    end

    test "start-anchored pattern only shadows start-anchored patterns starting with its body" do
      assert PatternMatcher.shadows?("^IOF", "^IOF")
      assert PatternMatcher.shadows?("^IOF", "^IOF ADICIONAL")
      assert PatternMatcher.shadows?("^IOF", "^IOF$")
      assert PatternMatcher.shadows?("^IOF", "^IOF ADICIONAL$")
      refute PatternMatcher.shadows?("^IOF", "EMPORIOFLOR")
      refute PatternMatcher.shadows?("^IOF", "IOF ADICIONAL")
      refute PatternMatcher.shadows?("^IOF", "IOF$")
      refute PatternMatcher.shadows?("^IOF", "^TAXA IOF")
    end

    test "end-anchored pattern only shadows end-anchored patterns ending with its body" do
      assert PatternMatcher.shadows?("IOF$", "IOF$")
      assert PatternMatcher.shadows?("IOF$", "TAXA IOF$")
      assert PatternMatcher.shadows?("IOF$", "^IOF$")
      assert PatternMatcher.shadows?("IOF$", "^TAXA IOF$")
      refute PatternMatcher.shadows?("IOF$", "TAXA IOF")
      refute PatternMatcher.shadows?("IOF$", "^IOF")
      refute PatternMatcher.shadows?("IOF$", "IOF ADICIONAL$")
    end

    test "exact pattern only shadows the identical exact pattern" do
      assert PatternMatcher.shadows?("^IOF$", "^IOF$")
      assert PatternMatcher.shadows?("^IOF$", " ^ iof $ ")
      refute PatternMatcher.shadows?("^IOF$", "^IOF")
      refute PatternMatcher.shadows?("^IOF$", "IOF$")
      refute PatternMatcher.shadows?("^IOF$", "IOF")
      refute PatternMatcher.shadows?("^IOF$", "^IOF ADICIONAL$")
    end

    test "degenerate patterns never shadow or get shadowed" do
      for bare <- ["", "   ", "^", "$", "^$"] do
        refute PatternMatcher.shadows?(bare, "IOF")
        refute PatternMatcher.shadows?("IOF", bare)
        refute PatternMatcher.shadows?(bare, bare)
      end
    end
  end
end
