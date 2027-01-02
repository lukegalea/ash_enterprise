defmodule AshEnterprise.Durability.BpmnSetupTest do
  @moduledoc """
  `mix ash_enterprise.bpmn.setup` as it runs for real: everything it writes is committed, the
  trigger index is running beside it, and the application's own queues take some of its jobs.
  The index is rebuilt from what has committed, which a sandboxed test cannot show.
  """

  # Serial: it commits to the tier's one database, and the trigger index has one name per node.
  use AshEnterprise.DurabilityCase, async: false

  import ExUnit.CaptureIO

  alias AshEnterprise.Bpmn.{Definition, Instance}
  alias AshEnterprise.Platform.{Seeder, SystemActor}
  alias AshEnterprise.Process.Resolver
  alias AshEnterprise.Security.AccessRequest
  alias Mix.Tasks.AshEnterprise.Bpmn.Setup

  test "every tenant's requests come to rest in a process, and a second run adds nothing" do
    start_supervised!(AshBpmn.Triggers.Index)
    Seeder.seed_privileges()
    tenants = for name <- ["one", "two"], do: tenant!(name)

    capture_io(fn -> Setup.run([]) end)
    first = Enum.map(tenants, &state/1)

    for %{requests: requests, instances: instances} <- first do
      assert length(requests) == 4
      assert Enum.frequencies(Map.values(instances)) == %{running: 3, completed: 1}
    end

    versions = versions()
    output = capture_io(fn -> Setup.run([]) end)

    refute output =~ ~r/^  published/m
    assert versions() == versions
    assert Enum.map(tenants, &state/1) == first
  end

  defp tenant!(name) do
    unique = "setup-#{name}-#{System.unique_integer([:positive])}"
    Seeder.seed_tenant(unique_name: unique, email: "#{unique}@example.com").organization.id
  end

  defp state(tenant) do
    %{
      requests: tenant |> read(AccessRequest) |> Enum.map(& &1.id) |> Enum.sort(),
      instances: tenant |> read(Instance) |> Map.new(&{&1.id, &1.status})
    }
  end

  defp versions do
    Resolver.platform_tenant()
    |> read(Definition)
    |> Enum.map(&{&1.key, &1.version})
    |> Enum.sort()
  end

  defp read(tenant, resource),
    do: Ash.read!(resource, actor: SystemActor.process(), tenant: tenant)
end
