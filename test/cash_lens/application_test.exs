defmodule CashLens.ApplicationTest do
  use CashLens.DataCase, async: false
  use Oban.Testing, repo: CashLens.Repo

  alias CashLens.Workers.RefreshExchangeRatesWorker

  describe "enqueue_boot_jobs/0" do
    setup do
      previous = Application.get_env(:cash_lens, :refresh_exchange_rates_on_boot)

      on_exit(fn ->
        Application.put_env(:cash_lens, :refresh_exchange_rates_on_boot, previous)
      end)
    end

    test "enqueues an exchange-rate refresh when the boot flag is on" do
      Application.put_env(:cash_lens, :refresh_exchange_rates_on_boot, true)

      assert :ok = CashLens.Application.enqueue_boot_jobs()
      assert_enqueued(worker: RefreshExchangeRatesWorker)
    end

    test "enqueues nothing when the boot flag is off (as in test)" do
      Application.put_env(:cash_lens, :refresh_exchange_rates_on_boot, false)

      assert :ok = CashLens.Application.enqueue_boot_jobs()
      refute_enqueued(worker: RefreshExchangeRatesWorker)
    end
  end

  test "the test environment does not refresh at boot" do
    refute Application.get_env(:cash_lens, :refresh_exchange_rates_on_boot)
  end

  test "config.exs refreshes at boot and schedules a daily refresh through Oban.Plugins.Cron" do
    config = Config.Reader.read!("config/config.exs", env: :dev, target: :host)
    cash_lens = Keyword.fetch!(config, :cash_lens)

    assert Keyword.fetch!(cash_lens, :refresh_exchange_rates_on_boot) == true

    plugins = cash_lens |> Keyword.fetch!(Oban) |> Keyword.fetch!(:plugins)
    assert {Oban.Plugins.Cron, cron_opts} = List.keyfind(plugins, Oban.Plugins.Cron, 0)
    assert {"0 12 * * *", RefreshExchangeRatesWorker} in Keyword.fetch!(cron_opts, :crontab)
  end
end
