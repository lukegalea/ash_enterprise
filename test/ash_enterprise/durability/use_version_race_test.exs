defmodule AshEnterprise.Durability.UseVersionRaceTest do
  @moduledoc """
  Two people put a version in use at the same moment, each on a connection of their own
  (`AshEnterprise.Process.Changes.UseVersion`).

  Both saw the same version in use. The tenant's audit lock has them answered one after the
  other, so the second is told that it changed. Without the lock both read what was in use before
  either had written, and the second silently replaced the first.
  """

  # Serial: `in_turn/3` counts the waiters on advisory locks in the whole database.
  use AshEnterprise.DurabilityCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3]

  alias AshEnterprise.Bpmn.Definition
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Process.{Binding, Version}

  setup do
    admin = tenant!()
    key = "race.k#{System.unique_integer([:positive])}"
    versions = for name <- ~w(One Two Three), do: publish!(key, name, admin.tenant)

    # Nobody chose yet, so the newest runs.
    %{admin: admin, key: key, versions: versions, seen: Version.mark(nil, List.last(versions))}
  end

  test "one is answered and the other is told the version in use changed", ctx do
    other =
      member!(ctx.admin, "Chooser", [{Binding, :create, :global}, {Definition, :read, :global}])

    [v1, v2, _newest] = ctx.versions

    choose = fn person, version ->
      fn ->
        Binding.use_version(:process, version.id, ctx.seen,
          actor: person.actor,
          tenant: ctx.admin.tenant
        )
      end
    end

    assert {{:ok, %{target_id: first}}, {:error, %Ash.Error.Invalid{} = refused}} =
             in_turn(ctx.admin.tenant, choose.(ctx.admin, v1), choose.(other, v2))

    assert first == v1.id
    assert Exception.message(refused) =~ "changed since you opened this page"

    assert %{target_id: kept, bound_by_id: by} =
             Binding.by_key!(:process, ctx.key,
               actor: SystemActor.process(),
               tenant: ctx.admin.tenant
             )

    assert {kept, by} == {v1.id, ctx.admin.user.id}
  end

  defp publish!(key, name, tenant) do
    opts = [actor: SystemActor.process(), tenant: tenant]

    %{key: key, name: name, xml: xml(name)}
    |> Definition.create!(opts)
    |> Definition.publish!(opts)
  end

  defp xml(name) do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <bpmn2:definitions xmlns:bpmn2="http://www.omg.org/spec/BPMN/20100524/MODEL">
      <bpmn2:process id="P" name="#{name}" isExecutable="true">
        <bpmn2:startEvent id="S"><bpmn2:outgoing>F</bpmn2:outgoing></bpmn2:startEvent>
        <bpmn2:endEvent id="E"><bpmn2:incoming>F</bpmn2:incoming></bpmn2:endEvent>
        <bpmn2:sequenceFlow id="F" sourceRef="S" targetRef="E"/>
      </bpmn2:process>
    </bpmn2:definitions>
    """
  end
end
