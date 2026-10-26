defmodule CashLensWeb.AssistantMarkdownTest do
  use ExUnit.Case, async: true

  alias CashLensWeb.AssistantMarkdown

  @sample """
  ## Resumo

  **Mercado** foi o maior gasto do mês.
  Veja os detalhes abaixo.

  - Mercado: R$ 1.200,00
  - Restaurantes: R$ 450,00

  Use o filtro `categoria=mercado` na tela de transações.

  ```
  total = 1650
  ```

  | Categoria | Valor |
  |---|---:|
  | Mercado | R$ 1.200,00 |
  | Restaurantes | R$ 450,00 |
  """

  defp html(text), do: text |> AssistantMarkdown.to_html() |> Phoenix.HTML.safe_to_string()

  defp doc(text), do: text |> html() |> LazyHTML.from_fragment()

  defp count(doc, selector), do: doc |> LazyHTML.query(selector) |> Enum.count()

  defp attribute_names(doc) do
    doc
    |> LazyHTML.query("*")
    |> LazyHTML.attributes()
    |> List.flatten()
    |> Enum.map(fn {name, _value} -> name end)
  end

  describe "formatting" do
    test "renders headings, bold, lists, inline code, code blocks and tables" do
      doc = doc(@sample)

      assert count(doc, "h2") == 1
      assert count(doc, "strong") == 1
      assert count(doc, "ul") == 1
      assert count(doc, "ul > li") == 2
      assert count(doc, "p > code") == 1
      assert count(doc, "pre > code") == 1
      assert count(doc, "table") == 1
      assert count(doc, "th") == 2
      assert count(doc, "td") == 4
    end

    test "leaves no literal Markdown markers in the visible text" do
      lines = @sample |> doc() |> LazyHTML.text() |> String.split("\n")

      refute Enum.any?(lines, &(&1 =~ "**"))
      refute Enum.any?(lines, &(&1 |> String.trim_leading() |> String.starts_with?("## ")))
      refute Enum.any?(lines, &(&1 |> String.trim_leading() |> String.starts_with?("- ")))
      assert Enum.any?(lines, &(&1 =~ "Mercado foi o maior gasto"))
    end

    test "a single newline inside a paragraph is a line break" do
      doc = doc("Setembro teve mais despesas.\nVeja abaixo.")

      assert count(doc, "p") == 1
      assert count(doc, "p > br") == 1
      assert LazyHTML.text(doc) =~ "Setembro teve mais despesas.\nVeja abaixo."
    end

    test "renders ordered lists, emphasis, strikethrough and block quotes" do
      doc = doc("1. um\n2. dois\n\n*leve* ~~velho~~\n\n> citação")

      assert count(doc, "ol > li") == 2
      assert count(doc, "em") == 1
      assert count(doc, "del") == 1
      assert count(doc, "blockquote") == 1
      assert LazyHTML.text(doc) =~ "citação"
    end
  end

  describe "sanitization" do
    @hostile """
    Antes <script>alert(1)</script> depois

    Foto <img src=x onerror=alert(1)> aqui

    <div style="color:red" onclick="alert(1)">bloco</div>

    <iframe src="https://evil.example/frame"></iframe>

    [x](javascript:alert(1)) [y](JaVaScRiPt:alert(1)) [z](data:text/html;base64,PHNjcmlwdD4=) [w](/relativo)

    ![p](https://evil.example/p.png)
    """

    test "removes scripts, images, event handlers, styles and unsafe links" do
      doc = doc(@hostile)

      for tag <- ~w(script img iframe style div) do
        assert count(doc, tag) == 0, "unexpected <#{tag}>"
      end

      names = attribute_names(doc)
      refute Enum.any?(names, &String.starts_with?(&1, "on"))
      refute "style" in names
      refute "src" in names

      hrefs = doc |> LazyHTML.query("a") |> LazyHTML.attribute("href")
      assert hrefs == []
      refute html(@hostile) =~ "evil.example/p.png"
    end

    test "raw HTML in the text is shown escaped, not interpreted" do
      out = html("Você tem <b>duas</b> contas.")
      assert out =~ "&lt;b&gt;duas&lt;/b&gt; contas."
      refute out =~ "<b>"
    end
  end

  describe "links" do
    test "every link opens in a new tab without referrer or opener" do
      doc = doc("[site](https://example.com) e https://auto.example.com e <mailto:a@b.example>")
      links = LazyHTML.query(doc, "a")

      assert Enum.count(links) == 3

      assert LazyHTML.attribute(links, "href") ==
               ["https://example.com", "https://auto.example.com", "mailto:a@b.example"]

      assert LazyHTML.attribute(links, "target") == ["_blank", "_blank", "_blank"]
      assert LazyHTML.attribute(links, "rel") |> Enum.uniq() == ["noopener noreferrer"]
    end
  end

  describe "failure" do
    test "text the renderer rejects falls back to escaped plain text" do
      out = html(<<0xFF, "<b>x</b>\nlinha">>)

      assert out =~ "&lt;b&gt;x&lt;/b&gt;"
      assert out =~ "<br>"
      refute out =~ "<b>"
    end
  end
end
