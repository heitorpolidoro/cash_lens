defmodule CashLens.Assistant.Tools do
  @moduledoc """
  The financial assistant's tool catalogue: read-only, user-scoped views over
  the same context functions that back the screens and `/api`.

  `definitions/0` is the list sent to the Messages API; `execute/4` runs one
  `tool_use` block for a user and returns a JSON-encodable result. Every
  executor only reads: balance healing is disabled (`heal: false`), no input
  carries an id, a user id or a query fragment, and outputs leave out bank
  names, institutions, internal ids, colours, icons and parser types.

  `execute/4` never raises. Invalid input and failures inside a context
  function come back as `{:error, %{"error" => message}}`, a short English
  message the model can read.
  """

  require Logger

  alias CashLens.Accounting
  alias CashLens.Accounts
  alias CashLens.Categories
  alias CashLens.Forecast
  alias CashLens.Installments
  alias CashLens.Repo
  alias CashLens.Transactions

  # Mirrors `Forecast.project/4`'s default horizon, which it does not expose.
  # A tool call that names no horizon gets the same projection as the screen.
  @forecast_default_horizon_days 365
  @max_forecast_occurrences 100
  @default_search_limit 50
  @default_history_months 6

  # Fills the open side of a one-sided date range: the transaction filter only
  # applies a range when both ends are present.
  @earliest_date "0001-01-01"
  @latest_date "9999-12-31"

  @tools [
    %{
      name: "search_transactions",
      description:
        "Searches the user's transactions, newest first, and returns them with the total " <>
          "match count and income/expense totals split into cash accounts and credit cards. " <>
          "Use it to find specific purchases or to total spending for a period, text, category or account.",
      params: [
        {"date_from", :date, "First date included (YYYY-MM-DD)."},
        {"date_to", :date, "Last date included (YYYY-MM-DD)."},
        {"search", :string, "Text contained in the transaction description (case-insensitive)."},
        {"category", :string, "Exact category name; its subcategories are included."},
        {"account", :string, "Exact account name."},
        {"type", {:enum, ["income", "expense"]}, "Only money coming in or only money going out."},
        {"limit", {:integer, 1, 100}, "How many transactions to list (default 50)."}
      ],
      required: []
    },
    %{
      name: "category_history",
      description:
        "Returns expense totals per category for each of the most recent months that have data. " <>
          "Use it to compare spending across months or spot a category growing.",
      params: [{"months", {:integer, 1, 24}, "How many recent months to return (default 6)."}],
      required: []
    },
    %{
      name: "month_breakdown",
      description:
        "Returns one month's spending per top-level category, cash basis, with paid credit-card " <>
          "bills opened into the categories of their purchases. Use it to explain where a month's money went.",
      params: [
        {"year", {:integer, 1900, 2100}, "Calendar year."},
        {"month", {:integer, 1, 12}, "Calendar month, 1 to 12."}
      ],
      required: ["year", "month"]
    },
    %{
      name: "recurring_items",
      description:
        "Lists the recurring income and expense items the forecast projects (salary, rent, " <>
          "subscriptions), with their day of month, amount and category.",
      params: [],
      required: []
    },
    %{
      name: "installments",
      description:
        "Lists the user's installment plans and loans with parcel value, parcels and debt " <>
          "remaining, interest rate when recorded, and start and end dates.",
      params: [],
      required: []
    },
    %{
      name: "forecast",
      description:
        "Projects the cash-account balance forward from today: starting balance, the date it " <>
          "reaches zero, how much is missing until the next salary, and the upcoming movements. " <>
          "Use it for questions about running out of money or affording something.",
      params: [{"horizon_days", {:integer, 1, 120}, "How many days ahead to project."}],
      required: []
    },
    %{
      name: "list_accounts",
      description:
        "Lists the user's open accounts by name with their latest recorded balance (null when " <>
          "none is recorded).",
      params: [],
      required: []
    }
  ]

  @tools_by_name Map.new(@tools, &{&1.name, &1})

  json_type = fn
    :date -> %{"type" => "string", "format" => "date"}
    :string -> %{"type" => "string"}
    {:enum, values} -> %{"type" => "string", "enum" => values}
    {:integer, min, max} -> %{"type" => "integer", "minimum" => min, "maximum" => max}
  end

  @definitions Enum.map(@tools, fn tool ->
                 properties =
                   Map.new(tool.params, fn {key, type, description} ->
                     {key, Map.put(json_type.(type), "description", description)}
                   end)

                 %{
                   "name" => tool.name,
                   "description" => tool.description,
                   "input_schema" => %{
                     "type" => "object",
                     "properties" => properties,
                     "required" => tool.required,
                     "additionalProperties" => false
                   }
                 }
               end)

  @doc """
  The seven tool definitions, in a fixed order, each with string keys `"name"`,
  `"description"` and `"input_schema"` (a JSON Schema object).
  """
  def definitions, do: @definitions

  @doc """
  Runs the tool `name` for `user` with the decoded `input` map.

  Returns `{:ok, map}` (JSON-encodable: amounts as decimal strings, dates as
  ISO-8601 strings) or `{:error, %{"error" => message}}`. Never raises.

  `opts` accepts `today:` (a `Date`), so the forecast and the remaining
  parcels are testable; production callers omit it.
  """
  def execute(user, name, input, opts \\ []) do
    with {:ok, tool} <- fetch_tool(name),
         {:ok, args} <- validate(tool, input) do
      run_safely(user, name, args, opts)
    else
      {:error, message} -> {:error, %{"error" => message}}
    end
  end

  defp fetch_tool(name) when is_binary(name) do
    case Map.fetch(@tools_by_name, name) do
      {:ok, tool} -> {:ok, tool}
      :error -> {:error, "unknown tool: #{name}"}
    end
  end

  defp fetch_tool(_name), do: {:error, "the tool name must be a string"}

  defp run_safely(user, name, args, opts) do
    case Repo.with_user(user.id, fn -> run(name, user, args, opts) end) do
      {:ok, result} -> {:ok, result}
      {:error, message} -> {:error, %{"error" => message}}
    end
  rescue
    exception ->
      Logger.error("assistant tool #{name} failed: #{inspect(exception.__struct__)}")
      {:error, %{"error" => "the #{name} tool failed; try again or use another tool"}}
  end

  # --- Input validation ------------------------------------------------------

  defp validate(_tool, input) when not is_map(input),
    do: {:error, "the input must be a JSON object"}

  defp validate(tool, input) do
    types = Map.new(tool.params, fn {key, type, _} -> {key, type} end)

    with :ok <- check_unknown_keys(input, types),
         :ok <- check_required(input, tool.required) do
      Enum.reduce_while(input, {:ok, %{}}, &cast_into(&1, &2, types))
    end
  end

  defp cast_into({key, value}, {:ok, acc}, types) do
    case cast(key, Map.fetch!(types, key), value) do
      {:ok, cast} -> {:cont, {:ok, Map.put(acc, key, cast)}}
      {:error, _} = error -> {:halt, error}
    end
  end

  defp check_unknown_keys(input, types) do
    case Enum.reject(Map.keys(input), &Map.has_key?(types, &1)) do
      [] -> :ok
      unknown -> {:error, "unknown field(s): #{Enum.map_join(unknown, ", ", &to_string/1)}"}
    end
  end

  defp check_required(input, required) do
    case Enum.reject(required, &Map.has_key?(input, &1)) do
      [] -> :ok
      missing -> {:error, "missing required field(s): #{Enum.join(missing, ", ")}"}
    end
  end

  defp cast(key, :date, value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> {:ok, date}
      {:error, _} -> {:error, "#{key} must be a date in YYYY-MM-DD format"}
    end
  end

  defp cast(key, :date, _value), do: {:error, "#{key} must be a date in YYYY-MM-DD format"}

  defp cast(_key, :string, value) when is_binary(value), do: {:ok, String.trim(value)}
  defp cast(key, :string, _value), do: {:error, "#{key} must be a string"}

  defp cast(key, {:enum, values}, value) do
    if value in values,
      do: {:ok, value},
      else: {:error, "#{key} must be one of: #{Enum.join(values, ", ")}"}
  end

  defp cast(_key, {:integer, min, max}, value)
       when is_integer(value) and value >= min and value <= max,
       do: {:ok, value}

  defp cast(key, {:integer, min, max}, _value),
    do: {:error, "#{key} must be an integer between #{min} and #{max}"}

  # --- Executors -------------------------------------------------------------

  defp run("search_transactions", user, args, _opts) do
    with {:ok, filters} <- transaction_filters(user, args) do
      limit = Map.get(args, "limit", @default_search_limit)
      summary = Transactions.get_filtered_summary(user, filters)

      {:ok,
       %{
         "transactions" =>
           user
           |> Transactions.list_transactions(filters, 1, limit)
           |> Enum.map(&transaction_out/1),
         "total_count" => Transactions.count_transactions(user, filters),
         "summary" => %{
           "cash" => summary_group_out(summary.cash),
           "cards" => summary_group_out(summary.cards)
         }
       }}
    end
  end

  defp run("category_history", user, args, _opts) do
    months =
      user
      |> Transactions.get_historical_category_summary(
        limit: Map.get(args, "months", @default_history_months)
      )
      |> Enum.map(fn %{year: year, month: month, categories: categories} ->
        %{
          "year" => year,
          "month" => month,
          "categories" =>
            categories
            |> Enum.sort_by(& &1.total, {:desc, Decimal})
            |> Enum.map(&%{"name" => &1.name, "total" => decimal(&1.total)})
        }
      end)

    {:ok, %{"months" => months}}
  end

  defp run("month_breakdown", user, %{"year" => year, "month" => month}, _opts) do
    rows =
      user
      |> Transactions.get_month_category_breakdown(year, month)
      |> Enum.map(&%{"name" => &1.name, "type" => &1.type, "total" => decimal(&1.total)})

    {:ok, %{"year" => year, "month" => month, "categories" => rows}}
  end

  defp run("recurring_items", user, _args, _opts) do
    items =
      user
      |> Forecast.list_recurring_items_with_category()
      |> Enum.map(fn item ->
        %{
          "label" => item.label,
          "day_of_month" => item.day_of_month,
          "amount" => decimal(item.amount),
          "active" => item.active,
          "is_salary" => item.is_salary,
          "category" => item.category && item.category.name
        }
      end)

    {:ok, %{"items" => items}}
  end

  defp run("installments", user, _args, opts) do
    month = opts |> today() |> Date.beginning_of_month()

    groups =
      user
      |> Installments.list_installment_groups()
      |> Enum.map(fn group ->
        %{
          "description_pattern" => group.description_pattern,
          "commitment_type" => Installments.commitment_type(group),
          "installments" => group.installments,
          "total_amount" => decimal(group.total_amount),
          "parcel_value" => decimal(Installments.parcel_value(group)),
          "remaining_parcels" => Installments.remaining_parcels(group, month),
          "remaining_debt" => decimal(Installments.remaining_debt(group, month)),
          "interest_rate" => decimal(group.interest_rate),
          "start_date" => date(group.start_date),
          "last_installment_date" => date(Installments.last_installment_date(group))
        }
      end)

    {:ok, %{"groups" => groups}}
  end

  defp run("forecast", user, args, opts) do
    accounts = Accounts.list_accounts(user)
    latest_balances = Accounting.list_latest_balances(user, accounts: accounts, heal: false)
    horizon = Map.get(args, "horizon_days", @forecast_default_horizon_days)

    projection =
      Forecast.project(user, horizon, today(opts),
        accounts: accounts,
        latest_balances: latest_balances
      )

    {:ok,
     %{
       "starting_balance" => decimal(projection.starting_balance),
       "zero_date" => date(projection.zero_date),
       "shortfall_until_salary" => shortfall_out(Forecast.shortfall_until_salary(projection)),
       "occurrences" =>
         projection.occurrences
         |> Enum.take(@max_forecast_occurrences)
         |> Enum.map(&occurrence_out/1)
     }}
  end

  defp run("list_accounts", user, _args, _opts) do
    accounts = Accounts.list_accounts(user, include_closed: false)

    balances =
      user
      |> Accounting.list_latest_balances(accounts: accounts, heal: false)
      |> Map.new(&{&1.account_id, &1.final_balance})

    {:ok,
     %{
       "accounts" =>
         Enum.map(accounts, fn account ->
           %{"name" => account.name, "balance" => decimal(Map.get(balances, account.id))}
         end)
     }}
  end

  # --- search_transactions helpers -------------------------------------------

  defp transaction_filters(user, args) do
    with {:ok, category_id} <- resolve_category(user, args["category"]),
         {:ok, account_id} <- resolve_account(user, args["account"]) do
      filters =
        %{
          "sort_order" => "desc",
          "search" => args["search"],
          "type" => args["type"],
          "category_id" => category_id,
          "account_id" => account_id
        }
        |> Map.merge(date_range(args["date_from"], args["date_to"]))
        |> Map.reject(fn {_key, value} -> is_nil(value) end)

      {:ok, filters}
    end
  end

  defp date_range(nil, nil), do: %{}

  defp date_range(from, to) do
    %{
      "date_from" => if(from, do: Date.to_iso8601(from), else: @earliest_date),
      "date_to" => if(to, do: Date.to_iso8601(to), else: @latest_date)
    }
  end

  # Names resolve only against the calling user's own rows, so another user's
  # names never match.
  defp resolve_category(_user, nil), do: {:ok, nil}

  defp resolve_category(user, name) do
    user
    |> Categories.list_categories()
    |> find_by_name(name)
    |> case do
      nil -> {:error, "unknown category: #{name}"}
      category -> {:ok, category.id}
    end
  end

  defp resolve_account(_user, nil), do: {:ok, nil}

  defp resolve_account(user, name) do
    user
    |> Accounts.list_accounts()
    |> find_by_name(name)
    |> case do
      nil -> {:error, "unknown account: #{name}"}
      account -> {:ok, account.id}
    end
  end

  defp find_by_name(records, name) do
    wanted = String.downcase(name)
    Enum.find(records, &(String.downcase(&1.name || "") == wanted))
  end

  # --- Serializers -----------------------------------------------------------

  defp transaction_out(transaction) do
    %{
      "date" => date(transaction.date),
      "description" => transaction.description,
      "amount" => decimal(transaction.amount),
      "account" => transaction.account && transaction.account.name,
      "category" => transaction.category && transaction.category.name
    }
  end

  defp summary_group_out(group) do
    %{
      "income" => decimal(group.income),
      "expenses" => decimal(group.expenses),
      "count" => group.count
    }
  end

  defp shortfall_out(nil), do: nil

  defp shortfall_out(shortfall) do
    %{
      "amount" => decimal(shortfall.amount),
      "salary_date" => date(shortfall.salary_date),
      "low_date" => date(shortfall.low_date)
    }
  end

  defp occurrence_out(occurrence) do
    %{
      "date" => date(occurrence.date),
      "label" => occurrence.item.label,
      "amount" => decimal(occurrence.item.amount),
      "balance_after" => decimal(occurrence.balance_after)
    }
  end

  defp decimal(nil), do: nil
  defp decimal(%Decimal{} = value), do: Decimal.to_string(value, :normal)

  defp date(nil), do: nil
  defp date(%Date{} = value), do: Date.to_iso8601(value)

  defp today(opts), do: Keyword.get_lazy(opts, :today, &Date.utc_today/0)
end
