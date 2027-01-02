defmodule AshEnterprise.Security.AssignAfterEndTest do
  @moduledoc """
  Assigning a role again after its assignment ended puts it in force again, for a person, for
  a team and through an access request
  (`AshEnterprise.Security.Changes.ReturnHeldAssignment`). An assignment in force keeps the
  end it has unless the call names another. SYNTHETIC.
  """

  use AshEnterprise.DataCase, async: true

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, tenant!: 1, member!: 3]

  require Ash.Query

  alias AshEnterprise.Accounts.{Team, TeamMembership}
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Platform.{Seeder, SystemActor}
  alias AshEnterprise.Process.ActionInvoker
  alias AshEnterprise.Security.{AccessRequest, ActorContext, Role, TeamRole, UserRole}

  # Write on teams makes the role privileged, so its assignment gets a review.
  @role "Writes teams"

  setup do
    admin = tenant!()
    opts = [actor: admin.actor, tenant: admin.tenant]
    member!(admin, @role, [{Team, :write, :global}])

    role =
      Role
      |> Ash.Query.filter(name == @role)
      |> Ash.read_one!(opts)

    person = member!(admin, "Nothing", []).user
    unit = admin.user.owning_business_unit_id

    team =
      Ash.create!(Team, %{name: "Crew", team_type: :owner, owning_business_unit_id: unit}, opts)

    %{
      opts: opts,
      tenant: admin.tenant,
      unit: unit,
      admin: admin.user,
      role: role,
      person: person,
      team: team
    }
  end

  defp in_days(days), do: DateTime.add(DateTime.utc_now(), days, :day)

  defp holds?(ctx) do
    ctx.person
    |> ActorContext.build(tenant: ctx.tenant)
    |> ActorContext.grant(Team, :write)
    |> Map.fetch!(:global?)
  end

  # Assigns the role to the person, or to their team.
  defp assign(ctx, to, extra, opts \\ nil)

  defp assign(ctx, :person, extra, opts) do
    UserRole.assign(
      Map.merge(%{user_id: ctx.person.id, role_id: ctx.role.id}, extra),
      opts || ctx.opts
    )
  end

  defp assign(ctx, :team, extra, opts) do
    TeamRole.assign(
      Map.merge(%{team_id: ctx.team.id, role_id: ctx.role.id}, extra),
      opts || ctx.opts
    )
  end

  defp assign!(ctx, to, extra \\ %{}) do
    assert {:ok, assignment} = assign(ctx, to, extra)
    assignment
  end

  defp join!(ctx),
    do: TeamMembership.create!(%{team_id: ctx.team.id, user_id: ctx.person.id}, ctx.opts)

  defp events(record, ctx) do
    EventLog
    |> Ash.Query.filter(record_id == ^record.id)
    |> Ash.Query.sort(sequence: :asc)
    |> Ash.read!(authorize?: false, tenant: ctx.tenant)
  end

  # The person is on the team, so a role of the team reaches them.
  setup %{} = ctx do
    join!(ctx)
    :ok
  end

  for to <- [:person, :team] do
    describe "a role assigned to a #{to}, again after it ended" do
      @describetag to: to

      test "with no end named, is in force with no end", %{to: to} = ctx do
        ended = assign!(ctx, to, %{valid_until: in_days(-1)})
        refute holds?(ctx)

        again = assign!(ctx, to)
        assert {again.id, again.valid_until} == {ended.id, nil}
        assert holds?(ctx)
      end

      test "with an end named, is in force until then", %{to: to} = ctx do
        assign!(ctx, to, %{valid_until: in_days(-1)})
        ends = in_days(5)

        assert DateTime.compare(assign!(ctx, to, %{valid_until: ends}).valid_until, ends) == :eq
        assert holds?(ctx)
      end

      # The security_alerts pack reviews an assignment stamped privileged.
      test "is recorded as an assignment, beside the period before it", %{to: to} = ctx do
        ended = assign!(ctx, to, %{valid_until: in_days(-1)})
        assign!(ctx, to)

        assert [first, second] = events(ended, ctx)
        assert first.data["valid_until"] == DateTime.to_iso8601(ended.valid_until)
        assert second.data["valid_until"] == nil

        for event <- [first, second] do
          assert {event.action, event.action_type} == {:assign, :create}
          assert %{"privileged" => true, "role_name" => @role} = event.metadata
        end
      end

      test "names who put it in force and when, or nobody for the system", %{to: to} = ctx do
        ended = assign!(ctx, to, %{valid_until: in_days(-1)})
        assert ended.created_by_id == ctx.opts[:actor].id

        other =
          member!(%{user: ctx.admin, tenant: ctx.tenant}, "Assigns", [
            {UserRole, :create, :global},
            {TeamRole, :create, :global}
          ])

        assert {:ok, again} = assign(ctx, to, %{}, actor: other.actor, tenant: ctx.tenant)
        assert {again.id, again.created_by_id} == {ended.id, other.user.id}
        assert DateTime.after?(again.created_on, ended.created_on)

        # Changing the end of one in force is a change, by whoever made it.
        assert changed = assign!(ctx, to, %{valid_until: in_days(3)})
        assert changed.created_by_id == other.user.id
        assert changed.modified_by_id == ctx.opts[:actor].id
        assert changed.created_on == again.created_on

        assign!(ctx, to, %{valid_until: in_days(-1)})
        seed = [actor: SystemActor.seed(), tenant: ctx.tenant]
        assert {:ok, by_system} = assign(ctx, to, %{}, seed)
        assert {by_system.id, by_system.created_by_id} == {ended.id, nil}
        assert by_system.modified_by_id == nil
        assert DateTime.after?(by_system.created_on, again.created_on)
      end

      test "after it was revoked, is in force", %{to: to} = ctx do
        revoked = assign!(ctx, to, %{valid_until: in_days(5)})
        Ash.destroy!(revoked, ctx.opts)
        refute holds?(ctx)

        assert assign!(ctx, to).valid_until == nil
        assert holds?(ctx)
      end
    end

    describe "a role assigned to a #{to}, again while it is in force" do
      @describetag to: to

      test "with nothing new is the same assignment, and records nothing", %{to: to} = ctx do
        for extra <- [%{}, %{valid_until: in_days(5)}] do
          held = assign!(ctx, to, extra)
          recorded = events(held, ctx)

          for again <- [%{}, Map.take(held, Map.keys(extra))] do
            assert %{id: id, valid_until: ends} = assign!(ctx, to, again)
            assert {id, ends} == {held.id, held.valid_until}
          end

          assert events(held, ctx) == recorded
        end
      end

      test "with another end, or none by name, is changed and recorded", %{to: to} = ctx do
        held = assign!(ctx, to, %{valid_until: in_days(5)})

        for ends <- [in_days(9), nil] do
          assert %{id: id, valid_until: ^ends} = assign!(ctx, to, %{valid_until: ends})
          assert id == held.id
        end

        assert length(events(held, ctx)) == 3
      end
    end

    describe "a role with operator-only privileges, assigned to a #{to}" do
      @describetag to: to

      # Putting an assignment in force again passes every check a first one passes.
      test "is refused to an administrator, ended or revoked before", %{to: to} = ctx do
        operator = tenant!(operator?: true)
        ctx = %{ctx | tenant: operator.tenant, opts: [actor: nil, tenant: operator.tenant]}
        seed = [actor: SystemActor.seed(), tenant: operator.tenant]

        role =
          Role |> Ash.Query.filter(name == "Platform Operator") |> Ash.read_one!(seed)

        other = member!(operator, "Assigner", [{UserRole, :create, :global}])
        unit = operator.user.owning_business_unit_id

        team =
          Ash.create!(
            Team,
            %{name: "Staff", team_type: :owner, owning_business_unit_id: unit},
            seed
          )

        admin = [
          actor:
            member!(operator, "All", [
              {UserRole, :create, :global},
              {TeamRole, :create, :global},
              {UserRole, :delete, :global}
            ]).actor,
          tenant: operator.tenant
        ]

        ctx = %{ctx | role: role, person: other.user, team: team}

        assert {:ok, ended} = assign(ctx, to, %{valid_until: in_days(-1)}, seed)
        assert {:error, error} = assign(ctx, to, %{}, admin)
        assert Exception.message(error) =~ "only the platform operator assigns a role"

        Ash.destroy!(ended, seed)
        assert {:error, error} = assign(ctx, to, %{}, admin)
        assert Exception.message(error) =~ "only the platform operator assigns a role"
      end
    end
  end

  describe "a person added to a team again after they were taken off it" do
    setup ctx do
      assign!(ctx, :team)
      membership = join!(ctx)
      Ash.destroy!(membership, ctx.opts)
      refute holds?(ctx)
      %{membership: membership}
    end

    test "is on the team, and holds its roles", ctx do
      assert join!(ctx).archived_at == nil
      assert ActorContext.team_ids_for(ctx.person.id, ctx.tenant) == [ctx.team.id]
      assert holds?(ctx)
    end

    test "is a member by whoever added them, or by nobody for the system", ctx do
      assert ctx.membership.created_by_id == ctx.opts[:actor].id

      again =
        TeamMembership.create!(%{team_id: ctx.team.id, user_id: ctx.person.id},
          actor: SystemActor.seed(),
          tenant: ctx.tenant
        )

      assert {again.id, again.created_by_id} == {ctx.membership.id, nil}
      assert DateTime.after?(again.created_on, ctx.membership.created_on)
    end

    # The security_alerts pack reviews a membership stamped privileged.
    test "is recorded with the stamp of a new member; once on it, nothing is", ctx do
      again = join!(ctx)
      recorded = events(again, ctx)

      assert %{action: :create, metadata: %{"privileged" => true} = metadata} =
               List.last(recorded)

      assert metadata["privileged_role_names"] == [@role]

      assert join!(ctx).id == again.id
      assert events(again, ctx) == recorded
    end
  end

  describe "an access request" do
    setup ctx do
      request =
        AccessRequest.submit!(
          %{justification: "SYNTHETIC reason", requested_role_id: ctx.role.id},
          actor: ctx.person,
          tenant: ctx.tenant,
          authorize?: false
        )

      %{request: request}
    end

    defp grant(ctx),
      do: ActionInvoker.invoke("grant_role", %{subject: ctx.request, tenant: ctx.tenant})

    defp outcome(ctx) do
      request = Ash.get!(AccessRequest, ctx.request.id, authorize?: false, tenant: ctx.tenant)
      {request.decision_outcome, request.granted_user_role_id}
    end

    test "for a role whose assignment ended puts it in force again", ctx do
      ended = assign!(ctx, :person, %{valid_until: in_days(-1)})

      assert :ok = grant(ctx)
      assert outcome(ctx) == {:granted, ended.id}
      assert holds?(ctx)
    end

    # A wider unit covers the one asked for; the request still gets its own assignment, which
    # stays when the other ends or is revoked.
    test "of a person who holds the role in a wider unit gives the one it asked for", ctx do
      branch =
        Ash.create!(
          AshEnterprise.Accounts.BusinessUnit,
          %{name: "Branch", parent_business_unit_id: ctx.unit},
          ctx.opts
        )

      wider = assign!(ctx, :person, %{scoping_business_unit_id: ctx.unit})

      request =
        AccessRequest.submit!(
          %{
            justification: "SYNTHETIC reason",
            requested_role_id: ctx.role.id,
            scoping_business_unit_id: branch.id
          },
          actor: ctx.person,
          tenant: ctx.tenant,
          authorize?: false
        )

      ctx = %{ctx | request: request}
      assert :ok = grant(ctx)
      assert {:granted, id} = outcome(ctx)
      assert Ash.get!(UserRole, id, ctx.opts).scoping_business_unit_id == branch.id

      Ash.destroy!(wider, ctx.opts)
      assert holds?(ctx)
    end

    # Asking again gets the same refusal, so the process ends and is not retried.
    test "for a role a rule refuses fails and says so, and leaves no assignment" do
      operator = tenant!(operator?: true)
      seed = [actor: SystemActor.seed(), tenant: operator.tenant]
      role = Role |> Ash.Query.filter(name == "Platform Operator") |> Ash.read_one!(seed)
      person = member!(operator, "Nothing", []).user

      request =
        AccessRequest.submit!(
          %{justification: "SYNTHETIC reason", requested_role_id: role.id},
          actor: person,
          tenant: operator.tenant,
          authorize?: false
        )

      ctx = %{request: request, tenant: operator.tenant}
      assert {:error, {:bpmn_error, "role_refused", %{"reason" => reason}}} = grant(ctx)
      assert reason =~ "only the platform operator assigns a role"
      assert outcome(ctx) == {:failed, nil}

      refute UserRole
             |> Ash.Query.filter(user_id == ^person.id and role_id == ^role.id)
             |> Ash.exists?(seed)
    end

    test "for a deleted role fails and says so, and is granted once the role is back", ctx do
      Ash.destroy!(ctx.role, ctx.opts)

      assert {:error, {:bpmn_error, "role_not_in_force", _details}} = grant(ctx)
      assert outcome(ctx) == {:failed, nil}

      # No assignment is left to come back with the role.
      ctx.role.id |> Role.get_archived!(ctx.opts) |> Role.restore!(ctx.opts)
      refute holds?(ctx)

      request = Ash.get!(AccessRequest, ctx.request.id, authorize?: false, tenant: ctx.tenant)
      assert :ok = grant(%{ctx | request: request})
      assert {:granted, _id} = outcome(ctx)
      assert holds?(ctx)
    end
  end

  test "the seeder's assign_role puts an ended assignment in force again", ctx do
    assign!(ctx, :person, %{valid_until: in_days(-1)})
    Seeder.assign_role(ctx.person, ctx.role, tenant: ctx.tenant)
    assert holds?(ctx)
  end
end
