defmodule CashLens.DevSqlLogConfigTest do
  # Not async: the test sets and deletes a process-global env var.
  use ExUnit.Case, async: false

  @var "CASH_LENS_SQL_LOG"

  setup do
    previous = System.get_env(@var)

    on_exit(fn ->
      if previous, do: System.put_env(@var, previous), else: System.delete_env(@var)
    end)

    :ok
  end

  defp repo_config do
    Config.Reader.read!("config/dev.exs", env: :dev)[:cash_lens][CashLens.Repo]
  end

  test "SQL logging is off by default" do
    System.delete_env(@var)

    assert repo_config()[:log] == false
    assert repo_config()[:stacktrace] == false
  end

  test "SQL logging stays off with CASH_LENS_SQL_LOG=0" do
    System.put_env(@var, "0")

    assert repo_config()[:log] == false
    assert repo_config()[:stacktrace] == false
  end

  test "SQL logging is enabled by CASH_LENS_SQL_LOG=1" do
    System.put_env(@var, "1")

    assert repo_config()[:log] == :debug
    assert repo_config()[:stacktrace] == true
  end

  test "SQL logging is enabled by CASH_LENS_SQL_LOG=true" do
    System.put_env(@var, "true")

    assert repo_config()[:log] == :debug
    assert repo_config()[:stacktrace] == true
  end
end
