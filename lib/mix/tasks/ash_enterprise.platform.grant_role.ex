defmodule Mix.Tasks.AshEnterprise.Platform.GrantRole do
  @shortdoc "Gives existing tenants a starter role (dry run unless --apply)"

  @moduledoc """
  Makes sure each tenant has one of the starter roles
  (`AshEnterprise.Platform.StarterRoles`), holding its grants. Administrators
  do not hold any of them implicitly. See
  `AshEnterprise.Platform.Seeder.ensure_role/3`.

      mix ash_enterprise.platform.grant_role --role on_call                  # every tenant, dry run
      mix ash_enterprise.platform.grant_role --role on_call --tenant acme    # one tenant (unique_name or id)
      mix ash_enterprise.platform.grant_role --role on_call --apply          # write it

  `--role` is a starter role's key: `data_steward`, `judgment_certifier`, `qa`,
  `on_call`, `builder`, or one a host adds on
  `config :ash_enterprise, :starter_roles`. An unknown key lists them all.
  An option it cannot read stops the task: a misspelt `--tenant` would
  otherwise mean every tenant.

  A new tenant gets the roles when it is seeded; this is for tenants
  provisioned before a role, or one of its grants, existed. Idempotent and
  additive: it creates the role if missing and adds the grants it lacks, never
  removes one, and assigns the role to nobody — an administrator does that in
  the role admin.

  It does not run at boot on purpose: adding a role to a customer's tenant is
  a deliberate act, so it is dry-run by default and prints what it would do.

  The platform operator is not a starter role: see
  `mix ash_enterprise.platform.grant_operator`.
  """

  use Mix.Task

  alias AshEnterprise.Mix.Helpers
  alias AshEnterprise.Platform.Seeder
  alias AshEnterprise.Platform.StarterRoles

  @requirements ["app.config"]

  @impl Mix.Task
  def run(argv) do
    opts = opts!(argv)
    recipe = recipe!(opts[:role])

    # Repo only: no Oban, no endpoint (iron law #23).
    Helpers.boot_repo()

    dry_run? = not Keyword.get(opts, :apply, false)

    reports = Seeder.regrant(recipe, tenant: opts[:tenant], dry_run?: dry_run?)

    Enum.each(reports, &Mix.shell().info(describe(recipe, &1)))

    if dry_run?, do: Mix.shell().info("\nDry run: nothing was written. Re-run with --apply.")
  end

  # A misspelt `--tenant` must not read as "every tenant".
  defp opts!(argv) do
    case OptionParser.parse(argv, strict: [role: :string, tenant: :string, apply: :boolean]) do
      {opts, [], []} ->
        opts

      {_opts, args, invalid} ->
        unread = Enum.map(invalid, &elem(&1, 0)) ++ args
        Mix.raise("nothing was done: cannot read #{Enum.join(unread, ", ")}")
    end
  end

  defp recipe!(key) do
    roles = StarterRoles.all()

    # Compared as text: an operator's typing never becomes an atom.
    Enum.find(roles, &(to_string(&1.key) == key)) ||
      Mix.raise(
        "--role must be a starter role's key: " <> Enum.map_join(roles, ", ", &to_string(&1.key))
      )
  end

  @doc false
  def describe(recipe, %{tenant: tenant, role: role, added: added}) do
    grants =
      case added do
        [] ->
          "no grants to add"

        added ->
          Enum.map_join(added, ", ", fn {resource, verb, depth} ->
            "#{resource} #{verb} (#{depth})"
          end)
      end

    "#{tenant}: #{recipe.name} #{role}; #{grants}"
  end
end
