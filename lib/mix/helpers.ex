# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshEnterprise.Mix.Helpers do
  @moduledoc """
  Shared boot for this application's mix tasks.

  Iron law #23 — mix tasks start only what they need. Most of these tasks used
  to require `app.start`, which boots the whole supervision tree: Oban (so
  queues consume jobs *while the task runs* — `audit.verify` was the worst
  offender), the `AshEvents` projector supervisor, the legacy `pg_notify`
  listener and PubSub. Side effects and boot time that a
  data-level task has no business paying for. See
  `docs/reviews/iron-law-audit.md`, fix item 3.

  What a Repo-backed Ash task actually needs, and what this module starts:

    * `app.config` — the task's `@requirements`; config loaded, project compiled
    * the configured Logger level applied (`apply_logger_level/0`)
    * the `:ecto_sql` and `:ash` applications
    * `AshEnterprise.Repo` running

  Not the mailer or the endpoint. A task that creates users does it through
  `AshEnterprise.Platform.Seeder.provision_user!/2`, which creates them already
  confirmed and sends nothing. `:register_with_password` would send a
  confirmation email whose link is built against the endpoint, and fail
  without it.

  Idempotent: safe to call again from a task invoked by another task (e.g.
  `ash_enterprise.seed` runs `ash_enterprise.legacy.project`), and a no-op
  after a full `app.start` (`ash_enterprise.bpmn.setup` still boots the whole
  tree, because draining Oban is the point of it).
  """

  @spec boot_repo() :: :ok
  def boot_repo do
    apply_logger_level()
    {:ok, _} = Application.ensure_all_started(:ecto_sql)
    {:ok, _} = Application.ensure_all_started(:ash)

    case AshEnterprise.Repo.start_link() do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
    end
  end

  @doc """
  Starts Oban for inserting jobs only, after `boot_repo/0`: no queues, no
  plugins, no leadership, so nothing runs while the task does. For a task whose
  action enqueues work for the application's own nodes to run (an approval's
  expiry timer, a trigger's job). A no-op when Oban is already running.

  Starts the `:oban` application first: an instance registers under
  `Oban.Registry`, which that application owns, and `app.config` starts no
  application.
  """
  @spec boot_oban_inserts() :: :ok
  def boot_oban_inserts do
    {:ok, _} = Application.ensure_all_started(:oban)

    config =
      :ash_enterprise
      |> Application.fetch_env!(Oban)
      |> Keyword.merge(queues: false, plugins: false, peer: false)

    case Oban.start_link(config) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
    end
  end

  @doc """
  Applies the configured `:logger` level to the Logger that is already
  running.

  `config/runtime.exs` sets the level from `LOG_LEVEL`, and `app.config`
  loads it into the application environment, but Logger started with the VM
  and reads its level only at start. `app.start` restarts Logger, so the
  application honours it; an `app.config` task does not, and without this it
  logs at dev's `:debug`: every Ecto query with its parameters, which on an
  instance holding real data are names and addresses. A no-op when no level
  is configured.
  """
  @spec apply_logger_level() :: :ok
  def apply_logger_level do
    case Application.get_env(:logger, :level) do
      nil -> :ok
      level -> Logger.configure(level: level)
    end
  end

  @doc """
  Stops the Repo `boot_repo/0` started, so the task can hand over to one that
  requires `app.start`.

  The application supervises its own Repo, so `app.start` after `boot_repo/0`
  fails with `failed to start child: AshEnterprise.Repo ... already started`.
  `ash_enterprise.seed` runs into this when it hands over to
  `ash_enterprise.legacy.project`, which needs the whole tree (see its
  comment on why). A no-op when the application is already running, because
  the Repo is then the application's and not this module's to stop.
  """
  @spec release_repo() :: :ok
  def release_repo do
    started? = List.keymember?(Application.started_applications(), :ash_enterprise, 0)

    if not started? and Process.whereis(AshEnterprise.Repo) do
      AshEnterprise.Repo.stop()
    end

    :ok
  end

  @doc """
  Loads the configured domains and every resource in them into memory.

  Under `app.start` the domain boot did this implicitly. Two things a
  minimal-boot task needs it for:

    * `function_exported?/2`-style introspection (ash_agent_tools'
      `describe_action/2`) does not load modules it checks.
    * Stored data round-trips through the `:atom` type: an `audit_events.action`
      value like `create_default_for_business_unit` only deserializes if that
      atom exists, and it comes into being when the resource that defines the
      action is loaded.

  The pattern is the one `Ash.Mix.Tasks.Helpers` uses for the `ash.*` codegen
  tasks: compile the domain, then compile each resource it declares.
  """
  @spec load_domain_resources() :: :ok
  def load_domain_resources do
    :ash_enterprise
    |> Application.get_env(:ash_domains, [])
    |> Enum.each(fn domain ->
      with {:module, domain} <- Code.ensure_compiled(domain) do
        domain
        |> Ash.Domain.Info.resources()
        |> Enum.each(&Code.ensure_compiled/1)
      end
    end)
  end

  @doc """
  The options of `argv` under `switches`, or a `Mix.Error` naming what `task` (the calling
  module, whose help the refusal points to) cannot read: an
  unknown option, one without its value, one given twice, a word that belongs to none. An
  option declared `:keep` may be given more than once.

  Every task here reads its options with this, or with `parse_args!/4` when it takes words
  too, before it does anything else: a task that drops an option acts on more, or on
  something else, than it was asked to.
  """
  @spec parse_opts!(module(), [String.t()], keyword()) :: keyword()
  def parse_opts!(task, argv, switches) do
    {opts, []} = parse_args!(task, argv, switches, 0)
    opts
  end

  @doc """
  As `parse_opts!/3`, for a task that also takes words that belong to no option, a file or a
  name: the options and at most `most` words. A word past those is refused.
  """
  @spec parse_args!(module(), [String.t()], keyword(), non_neg_integer()) ::
          {keyword(), [String.t()]}
  def parse_args!(task, argv, switches, most) do
    # Parsed as if every switch were `:keep`: otherwise the last of two wins in silence.
    keep_all = Keyword.new(switches, fn {key, type} -> {key, Enum.uniq([type, :keep])} end)
    {opts, words, invalid} = OptionParser.parse(argv, strict: keep_all)

    # `--tenant "$TENANT"` with the variable unset is `--tenant` without a value.
    empty = for {key, ""} <- opts, do: "--#{dashed(key)}"

    wrong =
      Enum.map(invalid, fn {option, _value} -> option end) ++ empty ++ Enum.drop(words, most)

    if wrong != [], do: cannot_read!(task, Enum.join(wrong, ", "))

    keys = for {key, _value} <- opts, switches[key] != :keep, do: key

    case Enum.uniq(keys -- Enum.uniq(keys)) do
      [] -> {opts, words}
      twice -> cannot_read!(task, Enum.map_join(twice, ", ", &"--#{dashed(&1)} given twice"))
    end
  end

  defp dashed(key), do: key |> to_string() |> String.replace("_", "-")

  defp cannot_read!(task, what),
    do:
      Mix.raise(
        "nothing was done: cannot read #{what} (see `mix help #{Mix.Task.task_name(task)}`)"
      )
end
