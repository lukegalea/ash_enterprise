defmodule Mix.Tasks.AshEnterprise.Bpmn.SetupTest do
  @moduledoc """
  `mix ash_enterprise.bpmn.setup` and the `ash_enterprise.bpmn.publish` it runs first: every
  tenant gets its requests from its own people, a second run adds nothing, a run that stopped
  half way is finished by the next, and a running process keeps the version it started on.
  """

  # Serial: the task reads and fills every tenant, publishes in the one platform organization and
  # drains the shared queues, and `Resolver` caches that organization for the whole node.
  use AshEnterprise.DataCase, async: false

  import ExUnit.CaptureIO
  import ExUnit.CaptureLog, only: [with_log: 1]

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.{Bpmn, Decisions}
  alias AshEnterprise.Platform.{Seeder, SystemActor}
  alias AshEnterprise.Process.Resolver
  alias AshEnterprise.Security.{AccessRequest, ActorContext}
  alias Mix.Tasks.AshEnterprise.Bpmn.{Publish, Setup}

  @grant "access_request.grant"

  setup do
    on_exit(&Resolver.forget_platform_tenant/0)
    Seeder.seed_privileges()
    %{first: tenant!("first"), second: tenant!("second")}
  end

  test "each tenant's requests are submitted by one of its own people, and started",
       %{first: first, second: second} do
    setup!()

    for %{organization: organization, user: user} <- [first, second] do
      requests = requests(organization.id)

      assert length(requests) == 4
      assert Enum.all?(requests, &(&1.owning_user_id == user.id))
      assert Enum.sort(Enum.map(requests, & &1.risk_tier)) == [:high, :high, :low, :medium]
      assert Enum.count(requests, &(&1.decision_outcome == :granted)) == 1
      assert length(instances(organization.id)) == 4
    end
  end

  test "a person whose authority is for another tenant is not asked to submit",
       %{first: first, second: second} do
    Repo.query!(
      "UPDATE users SET owning_business_unit_id = '#{first.business_unit.id}' " <>
        "WHERE id = '#{second.user.id}'"
    )

    assert setup!() =~ "nobody in this tenant may submit an access request"
    assert requests(second.organization.id) == []
    assert length(requests(first.organization.id)) == 4
  end

  test "a second run changes nothing, and says so", %{first: first, second: second} do
    setup!()
    before = state([first, second])

    output = setup!()

    assert state([first, second]) == before
    refute output =~ ~r/^  published/m
    assert output =~ "unchanged v1  #{@grant}"
    assert length(String.split(output, "requests already seeded")) == 3
  end

  test "a run after one tenant failed half way finishes that tenant only",
       %{first: first, second: second} do
    # The third of the second tenant's four requests is refused by the database.
    Repo.query!("""
    ALTER TABLE access_requests ADD CONSTRAINT stops_half_way
    CHECK (organization_id <> '#{second.organization.id}' OR requested_role_tier <> 'privileged')
    """)

    assert_raise Ash.Error.Unknown, ~r/stops_half_way/, fn -> setup!() end
    left = requests(second.organization.id)
    assert length(left) == 2
    assert instances(second.organization.id) == []

    Repo.query!("ALTER TABLE access_requests DROP CONSTRAINT stops_half_way")
    setup!()

    finished = requests(second.organization.id)
    assert length(finished) == 4
    assert ids(left) -- ids(finished) == []
    assert length(instances(second.organization.id)) == 4
    assert length(requests(first.organization.id)) == 4
    assert length(instances(first.organization.id)) == 4
  end

  test "requests no process answered are started by the next run", %{second: second} do
    tenant = second.organization.id
    last = "Standing report access for month-end."

    # As a run leaves it that stopped after its last request and before the sweep.
    Repo.query!("""
    ALTER TABLE access_requests ADD CONSTRAINT stops_before_the_last
    CHECK (organization_id <> '#{tenant}' OR justification <> '#{last}')
    """)

    assert_raise Ash.Error.Unknown, ~r/stops_before_the_last/, fn -> setup!() end
    Repo.query!("ALTER TABLE access_requests DROP CONSTRAINT stops_before_the_last")
    [%{requested_role_id: role} | _] = requests(tenant)
    submit!(second, last, role)
    assert instances(tenant) == []

    output = setup!()
    assert output =~ "starting the ones no process had answered"
    assert output =~ "each seeded request has its process"
    assert length(requests(tenant)) == 4
    assert length(instances(tenant)) == 4
  end

  test "the draft a stopped run left is published by the next one", %{first: first} do
    opts = opts(first.organization.id)

    Bpmn.Subscription.create!(
      %{
        key: "access_request.submitted",
        match_resource: "AshEnterprise.Security.AccessRequest",
        match_action: :submit,
        match_action_type: :create,
        guard_feel: "string length(data.justification) > 30",
        process_key: "access_request.grant"
      },
      opts
    )

    setup!()

    assert [%{status: :published, authority: :causing_person, version: 1}] =
             Ash.read!(Bpmn.Subscription, opts)
  end

  test "a tenant with requests of its own gets none added", %{first: first} do
    tenant = first.organization.id
    [own | _] = Ash.read!(AshEnterprise.Security.Role, actor: SystemActor.seed(), tenant: tenant)

    submit!(first, "Something this tenant asked itself.", own.id)

    assert setup!() =~ "has access requests of its own"
    assert length(requests(tenant)) == 1
  end

  describe "publishing" do
    test "every document is published once, however often the task runs" do
      first = publish!()
      versions = versions()

      assert first =~ "published v1  #{@grant}"
      assert Enum.all?(versions, fn {_key, numbers} -> numbers == [1] end)
      assert map_size(versions) == length(Path.wildcard("priv/{dmn,bpmn}/*.{dmn,bpmn}"))

      again = publish!()
      assert versions() == versions
      refute again =~ ~r/^  published/m
      assert length(Regex.scan(~r/^  unchanged v1/m, again)) == map_size(versions)
    end

    test "a document that differs from the latest version is published, even one seen before" do
      publish!()
      publish_other_grant!()

      assert publish!() =~ "published v3, the document differs from v2  #{@grant}"
      assert publish!() =~ "unchanged v3  #{@grant}"
      assert versions()[@grant] == [1, 2, 3]
    end

    test "identical versions an earlier run left stay as they are, and none is added" do
      publish!()
      tenant = Resolver.platform_tenant()
      [latest] = Bpmn.Definition.latest_published!(@grant, opts(tenant))
      republish!(latest.xml)
      assert versions()[@grant] == [1, 2]

      assert publish!() =~ "unchanged v2  #{@grant}"
      assert versions()[@grant] == [1, 2]
    end

    test "a running process keeps the version it started on", %{first: first} do
      setup!()
      publish_other_grant!()
      before = instances(first.organization.id)
      assert Enum.any?(before, &(&1.status == :running))

      assert publish!() =~ "published v3"

      assert pins(instances(first.organization.id)) == pins(before)
    end
  end

  defp tenant!(name) do
    unique = "#{name}-#{System.unique_integer([:positive])}"
    Seeder.seed_tenant(unique_name: unique, email: "#{unique}@example.com")
  end

  defp submit!(%{organization: organization, user: user}, justification, role) do
    AccessRequest.submit!(
      %{justification: justification, requested_role_id: role},
      actor: ActorContext.attach(user, ActorContext.build(user)),
      tenant: organization.id
    )
  end

  defp setup!, do: output(fn -> Setup.run([]) end)
  defp publish!, do: output(fn -> Publish.run([]) end)

  defp output(fun) do
    {output, _log} = with_log(fn -> capture_io(fun) end)
    output
  end

  defp opts(tenant), do: [actor: SystemActor.process(), tenant: tenant]

  defp publish_other_grant! do
    xml = File.read!("priv/bpmn/access_request_grant.bpmn")
    republish!(xml <> "<!-- another document -->")
  end

  defp republish!(xml) do
    opts = opts(Resolver.platform_tenant())

    %{key: @grant, name: "Grant", xml: xml}
    |> Bpmn.Definition.create!(opts)
    |> Bpmn.Definition.publish!(opts)
  end

  defp versions do
    for resource <- [Bpmn.Definition, Decisions.Definition],
        definition <- Ash.read!(resource, opts(Resolver.platform_tenant())),
        reduce: %{} do
      acc ->
        Map.update(
          acc,
          definition.key,
          [definition.version],
          &Enum.sort([definition.version | &1])
        )
    end
  end

  defp requests(tenant), do: Ash.read!(AccessRequest, opts(tenant))
  defp instances(tenant), do: Ash.read!(Bpmn.Instance, opts(tenant))
  defp ids(records), do: records |> Enum.map(& &1.id) |> Enum.sort()
  defp pins(instances), do: Map.new(instances, &{&1.id, &1.definition_id})

  defp state(tenants) do
    counts =
      for %{organization: %{id: tenant}} <- tenants,
          resource <- [AccessRequest, Bpmn.Instance, Bpmn.HumanTask, Bpmn.Subscription] do
        {tenant, resource,
         resource
         |> Ash.read!(opts(tenant))
         |> Enum.map(&{&1.id, Map.get(&1, :version_number)})
         |> Enum.sort()}
      end

    {versions(), length(Ash.read!(User, actor: SystemActor.seed())), counts}
  end
end
