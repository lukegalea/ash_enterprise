defmodule Mix.Tasks.AshEnterprise.Bpmn.Publish do
  @shortdoc "Publish the baseline processes and decisions into the platform organization"

  @moduledoc """
  Publishes every artifact in `priv/dmn/` and `priv/bpmn/` as a baseline.

  ## Baselines are code, not UI

  Publishing into the platform organization is deliberately impossible from the web. A baseline
  applies to every tenant that has not diverged, so changing one is a deployment act and the
  artifacts are reviewed files in the repository — the same arrangement `priv/legacy/schema.sql`
  has, applied by `mix ash_enterprise.legacy.setup`.

  A tenant customizing a process authors it in the designer, in its own tenant, and rebinds.
  That path goes through the UI precisely because it affects only them.

  ## Idempotent, by content hash

  Re-running publishes a document only when its digest differs from the one of the latest
  published version, and says which it did. That matters because this runs
  on every deploy: without it, each deploy would mint a new version of every baseline and every
  tenant tracking one would silently jump versions for no reason.

  The digest is the one the resource computes of the document as it stores it. A process
  definition is stored trimmed, so the file's own digest would differ by its last newline, and
  every run would publish every process again.

  A new version is for new instances. A running one keeps the version it started on.

  ## Decisions first

  A `businessRuleTask` is verified at publish time against the decision it names, so a process
  referencing an unpublished decision is refused — correctly, and confusingly if the order is
  wrong. Decisions are published first for that reason and not by preference.

      mix ash_enterprise.bpmn.publish
  """

  use Mix.Task

  alias AshEnterprise.Bpmn
  alias AshEnterprise.Decisions
  alias AshEnterprise.Mix.Helpers
  alias AshEnterprise.Platform.{Seeder, SystemActor}
  alias AshEnterprise.Process.Resolver

  @requirements ["app.config"]

  @impl Mix.Task
  def run(argv) do
    Helpers.parse_opts!(__MODULE__, argv, [])

    # Publishing compiles artifacts at write time and is idempotent by content
    # hash. It writes through Ash against the Repo and shells out to `xmllint`
    # for validation -- no Oban, no endpoint, no projectors (iron law #23;
    # docs/reviews/iron-law-audit.md, fix item 3). It runs on every deploy, so
    # the boot it skips is paid back each time.
    Helpers.boot_repo()

    organization = Seeder.seed_platform_organization()
    Mix.shell().info("platform organization: #{organization.id}")

    # Decisions before processes: see the moduledoc.
    published =
      publish_all("priv/dmn/*.dmn", Decisions.Definition, organization.id) ++
        publish_all("priv/bpmn/*.bpmn", Bpmn.Definition, organization.id)

    Resolver.forget_platform_tenant()

    Mix.shell().info("\n#{length(published)} document(s), published only where changed:")
    Enum.each(published, fn {key, status} -> Mix.shell().info("  #{status}  #{key}") end)
  end

  defp publish_all(glob, resource, tenant) do
    glob
    |> Path.wildcard()
    |> Enum.sort()
    |> Enum.map(&publish(&1, resource, tenant))
  end

  defp publish(path, resource, tenant) do
    key = key_for(path)
    opts = [actor: SystemActor.process(), tenant: tenant]
    input = %{key: key, name: humanize(key), xml: File.read!(path)}
    draft = Ash.Changeset.for_create(resource, :create, input, opts)
    digest = Ash.Changeset.get_attribute(draft, :content_hash)

    case List.first(resource.latest_published!(key, opts)) do
      %{content_hash: ^digest, version: version} ->
        {key, "unchanged v#{version}"}

      latest ->
        # Together, so a run that stops here leaves no draft in the way of the next.
        {:ok, version} = Ash.transact(resource, fn -> publish_draft(resource, draft, opts) end)
        {key, published(version, latest)}
    end
  end

  defp published(version, nil), do: "published v#{version}"

  defp published(version, latest),
    do: "published v#{version}, the document differs from v#{latest.version}"

  # The artifact's filename is its key, with the **last** underscore becoming the dot that
  # separates the subject from the thing being done to it:
  #
  #     access_request_risk.dmn   -> access_request.risk
  #     access_request_grant.bpmn -> access_request.grant
  #
  # The first underscore is the tempting one and it is wrong -- it yields `access.request_risk`,
  # which then fails to match the `ash:decision ref` in the process and produces a
  # publish-time refusal several steps away from the cause.
  defp key_for(path) do
    path
    |> Path.basename()
    |> Path.rootname()
    |> String.split("_")
    |> case do
      [single] -> single
      parts -> Enum.join(Enum.drop(parts, -1), "_") <> "." <> List.last(parts)
    end
  end

  defp publish_draft(resource, draft, opts) do
    definition = Ash.create!(draft)

    case definition.errors do
      errors when errors in [nil, []] ->
        resource.publish!(definition, opts).version

      errors ->
        # Refusing to publish a broken artifact is the point of compiling at write time. The
        # errors name the element, so print them rather than a summary.
        Mix.shell().error("\n#{definition.key} did not compile:")
        Enum.each(errors, fn e -> Mix.shell().error("  [#{e["path"]}] #{e["message"]}") end)
        Mix.raise("#{definition.key} could not be published")
    end
  end

  defp humanize(key) do
    key |> String.replace(~r/[._]/, " ") |> String.capitalize()
  end
end
