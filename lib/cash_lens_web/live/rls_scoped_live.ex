defmodule CashLensWeb.RlsScopedLive do
  @moduledoc """
  Runs each of a LiveView's data-loading callbacks inside one
  `CashLens.Repo.scoped/1` transaction, so the row-level security binding
  (`BEGIN`, `set_config`, `COMMIT`) is paid once per callback instead of once
  per query. A LiveView opts in by `use`-ing this module right after
  `use CashLensWeb, :live_view`.

  Whichever of `mount/3`, `handle_params/3`, `handle_event/3` and
  `handle_info/2` the module defines is wrapped (through `defoverridable` and
  `super`), so no handler is edited. LiveComponents and template rendering keep
  the per-query binding.

  Writes made by one callback commit together; an exception in it rolls them
  back (see `CashLens.Repo.scoped/1`).

  **Only for LiveViews whose callbacks never call an external service (the
  Anthropic or Pluggy APIs, any HTTP), start a task (`Task`, `start_async`),
  read or write files, or wait on another process.** The transaction would stay
  open, holding a pooled database connection, for as long as that takes.
  `ImportLive` and `AssistantPanelLive` are such LiveViews and must not use it.
  """

  @callbacks [mount: 3, handle_params: 3, handle_event: 3, handle_info: 2]

  defmacro __using__(_opts) do
    quote do
      @before_compile CashLensWeb.RlsScopedLive
    end
  end

  defmacro __before_compile__(env) do
    for {name, arity} <- @callbacks, Module.defines?(env.module, {name, arity}, :def) do
      args = Macro.generate_arguments(arity, __MODULE__)

      quote do
        defoverridable [{unquote(name), unquote(arity)}]

        @impl true
        def unquote(name)(unquote_splicing(args)) do
          CashLens.Repo.scoped(fn -> super(unquote_splicing(args)) end)
        end
      end
    end
  end
end
