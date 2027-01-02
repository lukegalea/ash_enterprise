defmodule AshEnterprise.Durability.AssignAfterEndRaceTest do
  @moduledoc """
  A role assigned again twice at once, after its assignment ended or was revoked: the two take
  turns on the tenant's audit lock, and the second finds what the first wrote, so there is one
  assignment in force and one event. SYNTHETIC.
  """

  # Serial: the writes commit to the one database, outside the sandbox.
  use AshEnterprise.DurabilityCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [member!: 3, tenant!: 0]

  alias AshEnterprise.Accounts.Team
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Security.{Role, TeamRole, UserRole}

  require Ash.Query

  setup do
    admin = tenant!()
    opts = [actor: admin.actor, tenant: admin.tenant]
    person = member!(admin, "Reads teams", [{Team, :read, :global}])
    role = Role |> Ash.Query.filter(name == "Reads teams") |> Ash.read_one!(opts)

    team =
      Ash.create!(
        Team,
        %{
          name: "Crew",
          team_type: :owner,
          owning_business_unit_id: admin.user.owning_business_unit_id
        },
        opts
      )

    %{
      tenant: admin.tenant,
      opts: opts,
      person: %{user_id: person.user.id, role_id: role.id},
      team: %{team_id: team.id, role_id: role.id}
    }
  end

  defp events(id, ctx) do
    EventLog
    |> Ash.Query.filter(record_id == ^id)
    |> Ash.count!(authorize?: false, tenant: ctx.tenant)
  end

  for {to, resource} <- [person: UserRole, team: TeamRole], was <- [:ended, :revoked] do
    @tag to: to, resource: resource, was: was
    test "a #{to}'s #{was} assignment", %{to: to, resource: resource, was: was} = ctx do
      key = Map.fetch!(ctx, to)
      past = DateTime.add(DateTime.utc_now(), -1, :day)
      old = resource.assign!(Map.put(key, :valid_until, past), ctx.opts)
      if was == :revoked, do: Ash.destroy!(old, ctx.opts)
      before = events(old.id, ctx)

      again = fn -> resource.assign(key, ctx.opts) end
      assert {{:ok, first}, {:ok, second}} = in_turn(ctx.tenant, again, again)

      assert {first.id, first.valid_until} == {second.id, nil}
      assert events(first.id, ctx) == if(first.id == old.id, do: before + 1, else: 1)
    end
  end
end
