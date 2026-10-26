defmodule CashLensWeb.AssistantMarkdown do
  @moduledoc """
  Renders the financial assistant's Markdown replies as sanitized HTML.

  The output of `to_html/1` is the only HTML the assistant panel injects
  unescaped. Its input is untrusted: it comes from the model and can echo the
  user's data (transaction descriptions, category names, screen context).

  The text is parsed as CommonMark plus GFM tables, strikethrough and
  autolinks, with a single newline rendered as `<br>`. Raw HTML in the text is
  escaped, never interpreted, and the rendered HTML then goes through an
  allow-list sanitizer (ammonia, via MDEx): only formatting tags survive, with
  no `on*` or `style` attribute; images are removed (the browser would fetch an
  image URL the model writes, leaking data to its host); a link keeps its
  `href` only for `http`, `https` and `mailto`, and every link opens in a new
  tab with `rel="noopener noreferrer"`. If rendering fails, the text comes back
  HTML-escaped, its line breaks kept.
  """

  @tags ~w(a blockquote br code del em h1 h2 h3 h4 h5 h6 hr li ol p pre strong
           table tbody td th thead tr ul)

  @options [
    extension: [table: true, strikethrough: true, autolink: true],
    render: [hardbreaks: true, escape: true, unsafe: false],
    sanitize: [
      tags: @tags,
      tag_attributes: %{
        "a" => ["href"],
        "ol" => ["start"],
        "td" => ["align"],
        "th" => ["align"]
      },
      generic_attributes: [],
      generic_attribute_prefixes: [],
      url_schemes: ["http", "https", "mailto"],
      url_relative: :deny,
      link_rel: "noopener noreferrer",
      set_tag_attribute_values: %{"a" => %{"target" => "_blank"}},
      clean_content_tags: ["script", "style"]
    ]
  ]

  @doc """
  Turns assistant `text` into sanitized HTML, ready to be rendered unescaped.
  """
  @spec to_html(String.t()) :: Phoenix.HTML.safe()
  def to_html(text) when is_binary(text) do
    case MDEx.to_html(text, @options) do
      {:ok, html} -> {:safe, html}
      {:error, _reason} -> plain(text)
    end
  rescue
    # A panic inside the native parser surfaces as an exception.
    _exception -> plain(text)
  end

  defp plain(text) do
    {:safe,
     [
       "<p>",
       text
       |> String.split("\n")
       |> Enum.map(&Phoenix.HTML.html_escape/1)
       |> Enum.map(&Phoenix.HTML.safe_to_string/1)
       |> Enum.intersperse("<br>\n"),
       "</p>"
     ]}
  end
end
