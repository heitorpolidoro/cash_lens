defmodule CashLens.Transactions.PatternMatcher do
  @moduledoc """
  Shared literal pattern matcher with optional `^` (starts-with) and `$` (ends-with) anchors.

  Used by category keyword auto-categorization, transfer rule pattern matching,
  and category keyword conflict detection so all three follow identical semantics:

  - Unanchored (`X`): normalized description contains `X`
  - Start-anchored (`^X`): normalized description starts with `X`
  - End-anchored (`X$`): normalized description ends with `X`
  - Exact (`^X$`): normalized description equals `X`

  All other characters (such as `.`, `*`, `%`, `_`, or mid-string `^`/`$`) are
  matched literally. Matching is case-insensitive against the normalized
  description (upcased, Unicode whitespace runs collapsed to a single space,
  trimmed).
  """

  @type parsed :: %{body: String.t(), starts?: boolean(), ends?: boolean()}

  @doc """
  Normalizes a transaction description for matching: `nil` becomes `""`;
  otherwise upcases, collapses Unicode whitespace runs to a single space, and trims.
  """
  @spec normalize_description(String.t() | nil) :: String.t()
  def normalize_description(nil), do: ""

  def normalize_description(description) when is_binary(description) do
    description
    |> String.upcase()
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
  end

  @doc """
  Parses a raw pattern string into `%{body: binary, starts?: boolean, ends?: boolean}`.

  Strips at most one leading `^` and at most one trailing `$`, then trims the
  remaining body. Degenerate inputs (`nil`, `""`, `"^"`, `"$"`, `"^$"`) parse
  with `body: ""`.
  """
  @spec parse(String.t() | nil) :: parsed()
  def parse(nil), do: %{body: "", starts?: false, ends?: false}

  def parse(pattern) when is_binary(pattern) do
    normalized = normalize_description(pattern)

    {starts?, rest} =
      case normalized do
        "^" <> tail -> {true, tail}
        other -> {false, other}
      end

    {ends?, body_raw} =
      if String.ends_with?(rest, "$") do
        {true, String.slice(rest, 0, String.length(rest) - 1)}
      else
        {false, rest}
      end

    %{body: String.trim(body_raw), starts?: starts?, ends?: ends?}
  end

  @doc """
  Returns `true` if `description` matches `pattern` (either a raw binary or a
  parsed pattern map). Degenerate patterns with an empty body always return `false`.
  """
  @spec match?(String.t() | nil, String.t() | parsed() | nil) :: boolean()
  def match?(description, pattern) do
    description
    |> normalize_description()
    |> match_normalized?(pattern)
  end

  @doc """
  Matches an already-normalized description against a raw or parsed pattern.
  """
  @spec match_normalized?(String.t(), String.t() | parsed() | nil) :: boolean()
  def match_normalized?(normalized_description, pattern) when is_binary(normalized_description) do
    case ensure_parsed(pattern) do
      %{body: ""} ->
        false

      %{body: body, starts?: true, ends?: true} ->
        normalized_description == body

      %{body: body, starts?: true, ends?: false} ->
        String.starts_with?(normalized_description, body)

      %{body: body, starts?: false, ends?: true} ->
        String.ends_with?(normalized_description, body)

      %{body: body, starts?: false, ends?: false} ->
        String.contains?(normalized_description, body)
    end
  end

  @doc """
  Returns `true` if `description` matches at least one pattern in `patterns`.
  """
  @spec matches_any?(String.t() | nil, [String.t() | parsed()] | nil) :: boolean()
  def matches_any?(_description, nil), do: false
  def matches_any?(_description, []), do: false

  def matches_any?(description, patterns) when is_list(patterns) do
    normalized = normalize_description(description)
    Enum.any?(patterns, &match_normalized?(normalized, &1))
  end

  @doc """
  Returns `true` when every description that matches `b` also matches `a`.

  Degenerate patterns with an empty body never shadow or get shadowed.
  """
  @spec shadows?(String.t() | parsed() | nil, String.t() | parsed() | nil) :: boolean()
  def shadows?(pattern_a, pattern_b) do
    a = ensure_parsed(pattern_a)
    b = ensure_parsed(pattern_b)

    do_shadows?(a, b)
  end

  defp do_shadows?(%{body: ""}, _b), do: false
  defp do_shadows?(_a, %{body: ""}), do: false

  defp do_shadows?(%{starts?: false, ends?: false, body: body_a}, %{body: body_b}) do
    String.contains?(body_b, body_a)
  end

  defp do_shadows?(%{starts?: true, ends?: false, body: body_a}, %{starts?: true, body: body_b}) do
    String.starts_with?(body_b, body_a)
  end

  defp do_shadows?(%{starts?: false, ends?: true, body: body_a}, %{ends?: true, body: body_b}) do
    String.ends_with?(body_b, body_a)
  end

  defp do_shadows?(
         %{starts?: true, ends?: true, body: body},
         %{starts?: true, ends?: true, body: body}
       ) do
    true
  end

  defp do_shadows?(_a, _b), do: false

  defp ensure_parsed(%{body: _, starts?: _, ends?: _} = parsed), do: parsed
  defp ensure_parsed(raw), do: parse(raw)
end
