defmodule AshEnterprise.Release do
  @moduledoc """
  Release tasks. This is how migrations run in production.

  ## Why `mix` is not available here

  A release does not ship Mix. `mix ash.migrate` works in development and does
  not exist on a production node, so migrations have to be invoked as release
  commands:

      bin/ash_enterprise eval "AshEnterprise.Release.migrate()"

  This trips people up because the development command and the production
  command are different, and nothing warns you — the deploy simply runs an
  application whose schema is behind its code.

  ## Ash specifics

  Ash generates migrations from resource snapshots, and the generated files are
  ordinary Ecto migrations, so `Ecto.Migrator` runs them. What differs is the
  ordering guarantee: `mix ash.codegen` may produce a *pair* of migrations (an
  extensions migration and a schema migration), and both must run. Running the
  repo's full pending set, as below, handles that.

  ## Multitenancy note

  This application uses attribute-based multitenancy, so there is exactly one
  schema and one migration path. Had it used schema-based multitenancy, every
  tenant would need its own migration run here — which is the single biggest
  operational cost of that strategy and part of why ADR 0003 did not choose it.
  """

  alias AshEnterprise.Process.EventStarts

  @app :ash_enterprise

  @doc """
  Runs all pending migrations.

  Safe to run on every deploy: `Ecto.Migrator` skips what has already run.

  Options, for tooling around the release rather than for a deploy:

    * `:repos` -- the repos to migrate; every repo in `:ecto_repos` by default.
    * `:to` -- migrate up to and including this version instead of everything pending.
    * `:migrations_path` -- a directory of migrations instead of the repo's own.
    * `:migrator_opts` -- more options for `Ecto.Migrator.run/4`.
  """
  def migrate(opts \\ []) do
    load_app()
    direction_opts = if opts[:to], do: [to: opts[:to]], else: [all: true]

    for repo <- Keyword.get(opts, :repos, repos()) do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &run(&1, :up, direction_opts, opts))
    end

    :ok
  end

  @doc """
  Rolls a repo back to `version`.

  Deliberately requires an explicit version rather than defaulting to "one
  step". A rollback is a decision someone should have to state precisely, at
  3am, in a command they can read back to a colleague.

  `version` is rolled back too: `rollback(repo, 20261101000000)` reverses that
  migration and everything after it, and leaves the one before it applied.
  `opts` are `:migrations_path` and `:migrator_opts`, as for `migrate/1`.
  """
  def rollback(repo, version, opts \\ []) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &run(&1, :down, [to: version], opts))
    :ok
  end

  defp run(repo, direction, direction_opts, opts) do
    migrator_opts = Keyword.merge(direction_opts, Keyword.get(opts, :migrator_opts, []))

    case opts[:migrations_path] do
      nil -> Ecto.Migrator.run(repo, direction, migrator_opts)
      path -> Ecto.Migrator.run(repo, path, direction, migrator_opts)
    end
  end

  @doc """
  Seeds the privilege catalogue.

  Idempotent and safe on every deploy — and it SHOULD run on every deploy,
  because the catalogue is derived from the resource list. A resource added
  without re-seeding has no privileges, which makes access to it ungrantable:
  a silent failure that looks like a permissions bug.

  Tenant provisioning is deliberately NOT here. Creating tenants is a business
  operation, not a deployment step.
  """
  def seed_privileges do
    load_app()
    {:ok, _} = Application.ensure_all_started(@app)
    AshEnterprise.Platform.Seeder.seed_privileges()
  end

  @doc """
  Verifies the audit log's hash chains and prints the result, as
  `mix ash_enterprise.audit.verify` does where Mix exists:

      bin/ash_enterprise eval "AshEnterprise.Release.audit_verify()"
      bin/ash_enterprise eval 'AshEnterprise.Release.audit_verify("0198f3a4-...", halt?: true)'

  `tenant` limits it to one organization's chain. Returns the `AshEnterprise.Audit.Verify`
  report. A chain that cannot be read is reported with its error and the others are still
  verified. With `halt?: true` a broken or unreadable chain stops the VM with status 1, so
  a scheduler or a deploy script can act on it. Nothing is written.
  """
  def audit_verify(tenant \\ nil, opts \\ []) do
    load_app()

    # The repo and Ash, not the supervision tree: a verifier must not drain the queues.
    :ok = AshEnterprise.Mix.Helpers.boot_repo()
    report = AshEnterprise.Audit.Verify.report(tenant, Keyword.take(opts, [:verifier]))

    Enum.each(AshEnterprise.Audit.Verify.lines(report), &IO.puts/1)
    if report.status == :broken and opts[:halt?], do: System.halt(1)
    report
  end

  @doc """
  Writes the audit package for one tenant and period to a directory, as
  `mix ash_enterprise.audit.export` does where Mix exists:

      bin/ash_enterprise eval 'AshEnterprise.Release.audit_export(tenant: "0198f3a4-...", as: "auditor@example.com", from: "2026-01-01", to: "2027-01-01", out: "/tmp/audit-2026")'

  Options are the Mix task's flags, as strings. `{:ok, package}` or `{:error, message}`; a
  broken chain is reported and still written, as the package says so itself.
  """
  def audit_export(opts) do
    load_app()

    :ok = AshEnterprise.Mix.Helpers.boot_repo()
    AshEnterprise.Mix.Helpers.load_domain_resources()
    result = AshEnterprise.Audit.Package.Files.export(opts)

    case result do
      {:ok, package} ->
        {info, errors} = AshEnterprise.Audit.Package.Files.summary(opts[:out], package)
        Enum.each(info, &IO.puts/1)
        Enum.each(errors, &IO.puts(:stderr, &1))

      {:error, message} ->
        IO.puts(:stderr, message)
    end

    result
  end

  @doc """
  Reports which process version each tenant's events start, and with `apply: true` holds every
  tenant at it (`AshEnterprise.Process.EventStarts`), as
  `mix ash_enterprise.bpmn.event_starts` does where Mix exists:

      bin/ash_enterprise eval "AshEnterprise.Release.bind_event_starts()"
      bin/ash_enterprise eval "AshEnterprise.Release.bind_event_starts(apply: true)"

  Keep the `written` lines: they name what `rollback_event_starts/2` takes. An `apply` that
  refuses or stops ends the VM with status 1, unless `halt?: false`.
  """
  def bind_event_starts(opts \\ []) do
    boot_event_starts()

    if opts[:apply] do
      # Said as each tenant commits: a run that dies later leaves rows, and a rollback needs
      # their ids.
      result = EventStarts.apply(&say(EventStarts.written_lines(&1), false, opts))
      say(EventStarts.apply_lines(result), elem(result, 0) != :ok, opts)
      result
    else
      rows = EventStarts.report()
      say(EventStarts.lines(rows) ++ by_hand_lines(), false, opts)
      rows
    end
  end

  @doc """
  Compares what each tenant's events start with what they would start once the engine asks the
  definition loader. Writes nothing. A difference nobody is known to have chosen ends the VM
  with status 1, unless `halt?: false`, and is what this returns. One a person or a release
  chose is printed apart, as is what only a person can start.
  """
  def check_event_starts(opts \\ []) do
    boot_event_starts()
    differences = EventStarts.differences()
    unexplained = EventStarts.unexplained(differences)
    lines = EventStarts.difference_lines(differences) ++ by_hand_lines()
    say(lines, unexplained != [], opts)
    unexplained
  end

  @doc """
  Records which version a tenant runs, and who chose it: what settles a row
  `bind_event_starts/1` counts as "to be settled by a person" (`EventStarts.choose/3`).

      bin/ash_enterprise eval 'AshEnterprise.Release.choose_event_start("<tenant>", "<version id>", "<person id>")'

  An id that is not one of the tenant's ends the VM with status 1, unless `halt?: false`.
  """
  def choose_event_start(tenant, definition_id, person_id, opts \\ []) do
    boot_event_starts()
    result = EventStarts.choose(tenant, definition_id, person_id)
    say([EventStarts.chosen_line(result)], elem(result, 0) != :ok, opts)
    result
  end

  @doc """
  Deletes the Bindings `bind_event_starts(apply: true)` wrote, by the ids it printed, where
  nobody has changed them since. A kept one ends the VM with status 1, unless `halt?: false`.
  """
  def rollback_event_starts(ids, opts \\ []) when is_list(ids) do
    boot_event_starts()
    result = EventStarts.rollback(ids)
    say(EventStarts.rollback_lines(result), result.kept != [], opts)
    result
  end

  # The repo and Ash, not the supervision tree: nothing may sweep or publish meanwhile.
  defp boot_event_starts do
    load_app()
    :ok = AshEnterprise.Mix.Helpers.boot_repo()
    AshEnterprise.Mix.Helpers.load_domain_resources()
  end

  defp by_hand_lines, do: EventStarts.by_hand_lines(EventStarts.by_hand())

  defp say(lines, failed?, opts) do
    Enum.each(lines, &IO.puts/1)
    if failed? and Keyword.get(opts, :halt?, true), do: System.halt(1)
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    Application.load(@app)
  end
end
