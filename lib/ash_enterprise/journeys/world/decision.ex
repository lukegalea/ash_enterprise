defmodule AshEnterprise.Journeys.World.Decision do
  @moduledoc """
  A decision a journey's organization has made its own.

  The three baseline decisions of `priv/dmn/` are published into the platform
  organization, as `mix ash_enterprise.bpmn.publish` publishes them. The organization
  then forks the one the journey names (`AshEnterprise.Process.Resolver.fork/4`, what
  the catalogue's Customize button calls), raises its justification threshold from 40
  to 80 characters, publishes that version as its administrator, and binds it
  (`AshEnterprise.Process.Binding`), which is what makes it the version its processes
  ask. Publishing alone does not bind.

  The bound name is the decision's key, such as `access_request.risk`.
  """

  @behaviour AshEnterprise.Journeys.World.Record

  # Sobelow reads `@sobelow_skip` from the source AST; persisting it keeps
  # the attribute from reading as unused. The path is a fixed file in this app's
  # own priv directory: no input reaches it.
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  alias AshEnterprise.Decisions.Definition
  alias AshEnterprise.Platform.Seeder
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Process.{Binding, Resolver}
  alias AshEnterprise.Security.ActorContext

  @baselines %{
    "access_request.risk" => "access_request_risk.dmn",
    "canonical_planning.requirements" => "canonical_planning_requirements.dmn",
    "mdm_match.bands" => "mdm_match_bands.dmn"
  }

  # The baseline's threshold, as its document writes it, and the organization's own.
  @thresholds [{"&lt; 40", "&lt; 80"}, {"&gt;= 40", "&gt;= 80"}]

  @impl true
  def prepare!(_context), do: :ok

  @impl true
  def seed!(key, %{tenant: tenant, admin: admin}) do
    platform = Seeder.seed_platform_organization()
    Enum.each(@baselines, &publish_baseline!(&1, platform.id))
    Resolver.forget_platform_tenant()

    actor = ActorContext.attach(admin, ActorContext.build(admin, tenant: tenant))
    opts = [actor: actor, tenant: tenant]

    {:ok, draft} = Resolver.fork(:decision, key, tenant, actor)

    xml =
      Enum.reduce(@thresholds, draft.xml, fn {from, to}, xml ->
        String.replace(xml, from, to)
      end)

    published = draft |> Definition.save_xml!(xml, opts) |> Definition.publish!(opts)

    Binding.bind!(
      %{
        kind: :decision,
        key: key,
        source: :tenant,
        target_id: published.id,
        bound_version: published.version,
        forked_from_version: 1,
        bound_by_id: admin.id
      },
      actor: SystemActor.process(),
      tenant: tenant
    )

    published
  end

  @sobelow_skip ["Traversal.FileModule"]
  defp publish_baseline!({key, file}, platform) do
    opts = [actor: SystemActor.process(), tenant: platform]
    xml = :ash_enterprise |> Application.app_dir(["priv", "dmn", file]) |> File.read!()
    name = key |> String.replace(~r/[._]/, " ") |> String.capitalize()

    %{key: key, name: name, xml: xml}
    |> Definition.create!(opts)
    |> Definition.publish!(opts)
  end
end
