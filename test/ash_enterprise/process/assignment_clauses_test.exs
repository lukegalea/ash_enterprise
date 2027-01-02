defmodule AshEnterprise.Process.AssignmentClausesTest do
  @moduledoc """
  Whom each candidate clause of `AshEnterprise.Process.AssignmentResolver` names, asked
  directly: the people of the organization a clause describes at the moment it is asked.
  SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: true

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3, deactivate!: 1]

  require Ash.Query

  alias AshEnterprise.Accounts.{Team, TeamMembership, User}
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Process.AssignmentResolver
  alias AshEnterprise.Security.{Role, TeamRole, UserRole}
  alias AshEnterprise.Test.Execution.Authority

  @role "Clinic lead"

  setup do
    admin = tenant!()
    %{admin: admin, lead: member!(admin, @role, [])}
  end

  defp seed(tenant), do: [actor: SystemActor.seed(), tenant: tenant]

  defp named(clause, ctx, subject \\ nil) do
    {:ok, candidates} =
      AssignmentResolver.candidates([clause], %{tenant: ctx.admin.tenant, subject: subject})

    assert Enum.all?(candidates, &is_map(&1.basis))
    for candidate <- candidates, do: Map.take(candidate, [:type, :id])
  end

  defp holders(ctx), do: named(%{"kind" => "role", "of" => @role}, ctx)
  defp user(person), do: %{type: :user, id: person.user.id}

  defp role!(ctx),
    do: Role |> Ash.Query.filter(name == @role) |> Ash.read_one!(seed(ctx.admin.tenant))

  defp in_force(person) do
    id = person.user.id

    UserRole
    |> Ash.Query.for_read(:in_force, %{}, seed(person.tenant))
    |> Ash.Query.filter(user_id == ^id)
    |> Ash.count!()
  end

  defp until!(person, at) do
    id = person.user.id

    UserRole
    |> Ash.Query.filter(user_id == ^id)
    |> Ash.read_one!(seed(person.tenant))
    |> Ash.Changeset.for_update(:set_valid_until, %{valid_until: at}, seed(person.tenant))
    |> Ash.update!()
  end

  defp from_now(seconds), do: DateTime.add(DateTime.utc_now(), seconds, :second)

  defp managed_by!(person, manager) do
    person.user
    |> Ash.Changeset.for_update(:assign_manager, %{manager_id: manager.user.id},
      authorize?: false
    )
    |> Ash.update!()
  end

  defp managers(person, ctx) do
    named(%{"kind" => "manager_of", "of" => "subject.id"}, ctx, struct(User, id: person.user.id))
  end

  describe "a role clause" do
    test "names a holder whose assignment has no end, or a later one", ctx do
      assert holders(ctx) == [user(ctx.lead)]

      until!(ctx.lead, from_now(3600))
      assert holders(ctx) == [user(ctx.lead)]
    end

    test "names nobody for an assignment past its end", ctx do
      until!(ctx.lead, from_now(-1))
      assert holders(ctx) == []
    end

    test "names nobody for a revoked assignment", ctx do
      Authority.revoke_roles!(ctx.lead)
      assert holders(ctx) == []
    end

    test "names nobody for a role that was deleted", ctx do
      assert in_force(ctx.lead) == 1
      ctx |> role!() |> Ash.destroy!(authorize?: false, tenant: ctx.admin.tenant)
      assert holders(ctx) == []
      assert in_force(ctx.lead) == 0
    end

    test "names active people only", ctx do
      deactivate!(ctx.lead)
      assert holders(ctx) == []
    end

    test "names people of the organization only", ctx do
      other = tenant!()
      foreign = member!(other, @role, [])
      assert holders(ctx) == [user(ctx.lead)]
      assert holders(%{ctx | admin: other}) == [user(foreign)]

      Authority.move_to!(ctx.lead, other)
      assert holders(ctx) == []
    end

    test "names nobody for a role held through a team", ctx do
      member = member!(ctx.admin, "Porter", [])
      unit = ctx.admin.user.owning_business_unit_id
      opts = seed(ctx.admin.tenant)

      team =
        Ash.create!(
          Team,
          %{name: "Leads", team_type: :owner, owning_business_unit_id: unit},
          opts
        )

      Ash.create!(TeamMembership, %{user_id: member.user.id, team_id: team.id}, opts)

      Ash.create!(
        TeamRole,
        %{team_id: team.id, role_id: role!(ctx).id, scoping_business_unit_id: unit},
        opts
      )

      assert holders(ctx) == [user(ctx.lead)]
    end
  end

  describe "a manager clause" do
    test "names the manager, an active person of the organization", ctx do
      manager = member!(ctx.admin, "Head of clinic", [])
      managed_by!(ctx.lead, manager)
      assert managers(ctx.lead, ctx) == [user(manager)]

      deactivate!(manager)
      assert managers(ctx.lead, ctx) == []
    end

    test "names nobody of another organization", ctx do
      managed_by!(ctx.lead, tenant!())
      assert managers(ctx.lead, ctx) == []
    end
  end
end
