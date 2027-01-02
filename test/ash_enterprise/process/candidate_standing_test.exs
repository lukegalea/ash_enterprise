defmodule AshEnterprise.Process.CandidateStandingTest do
  @moduledoc """
  A person who acts on a human task still qualifies for it
  (`AshEnterprise.Process.CandidateStanding`): each clause that names a candidate, a process's
  task and one with no process, every door an act comes through, rows that do not say what named
  them, and a claim freed from a holder who no longer qualifies.

  The acts run through the `HumanTask` doors as the person, whose actor is built afresh. An act
  meeting the end of a role in another transaction is in
  `AshEnterprise.Durability.CandidateStandingTest`. SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: true

  use Oban.Testing, repo: AshEnterprise.Repo

  import AshEnterprise.Test.DailyFixtures,
    only: [tenant!: 0, member!: 3, actor: 1, deactivate!: 1]

  require Ash.Query

  alias AshEnterprise.Accounts.{Team, TeamMembership}
  alias AshEnterprise.Bpmn.{Definition, HumanTask, ProcessEvent, TaskCandidate}
  alias AshEnterprise.Execution.Resolution
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Process.{AssignmentResolver, CandidateRenewal, CandidateStanding}
  alias AshEnterprise.Security.{Role, UserRole}
  alias AshEnterprise.Test.Execution.Authority

  @role "Clinic lead"
  @role_clause ~s|<ash:candidate kind="role" of="#{@role}"/>|

  setup do
    admin = tenant!()
    lead = member!(admin, @role, [])
    second = member!(admin, "Front desk", [])
    role_id = role!(admin.tenant, @role).id
    grant!(second, role_id)
    %{admin: admin, tenant: admin.tenant, lead: lead, second: second, role_id: role_id}
  end

  defp seed(tenant), do: [actor: SystemActor.seed(), tenant: tenant]
  defp system(tenant), do: [authorize?: false, tenant: tenant]

  defp role!(tenant, name),
    do: Role |> Ash.Query.filter(name == ^name) |> Ash.read_one!(system(tenant))

  defp grant!(person, role_id, attrs \\ %{}) do
    Ash.create!(
      UserRole,
      Map.merge(
        %{
          user_id: person.user.id,
          role_id: role_id,
          scoping_business_unit_id: person.user.owning_business_unit_id
        },
        attrs
      ),
      [action: :assign] ++ seed(person.tenant)
    )
  end

  defp end_role!(person, role_id),
    do: set_end!(person, role_id, DateTime.add(DateTime.utc_now(), -1, :second))

  defp give_back!(person, role_id), do: set_end!(person, role_id, nil)

  defp set_end!(person, role_id, valid_until) do
    id = person.user.id

    UserRole
    |> Ash.Query.filter(user_id == ^id and role_id == ^role_id)
    |> Ash.read_one!(system(person.tenant))
    |> Ash.update!(
      %{valid_until: valid_until},
      [action: :set_valid_until] ++ seed(person.tenant)
    )
  end

  defp managed_by!(person, manager) do
    person.user
    |> Ash.reload!(authorize?: false)
    |> Ash.Changeset.for_update(:assign_manager, %{manager_id: manager.user.id},
      authorize?: false
    )
    |> Ash.update!()
  end

  defp team!(ctx, members) do
    team =
      Ash.create!(
        Team,
        %{
          name: "Team #{System.unique_integer([:positive])}",
          team_type: :owner,
          owning_business_unit_id: ctx.admin.user.owning_business_unit_id
        },
        seed(ctx.tenant)
      )

    for member <- members do
      Ash.create!(
        TeamMembership,
        %{user_id: member.user.id, team_id: team.id},
        seed(ctx.tenant)
      )
    end

    team
  end

  # -- tasks ------------------------------------------------------------------------

  # The one user task of a process about `subject`, its candidates named by `clauses`.
  defp process_task!(ctx, clauses, subject \\ nil, exclusions \\ "") do
    opts = [actor: SystemActor.process(), tenant: ctx.tenant]
    key = "standing.t#{System.unique_integer([:positive])}"
    subject = subject || ctx.admin
    record = if is_struct(subject), do: subject, else: subject.user

    definition =
      %{key: key, name: key, xml: xml(clauses, exclusions)}
      |> Definition.create!(opts)
      |> Definition.publish!(opts)

    {:ok, instance} =
      AshBpmn.start_instance(
        AshEnterprise.Bpmn,
        [
          definition: definition,
          subject_type: to_string(record.__struct__),
          subject_id: record.id,
          execution_context: :live
        ] ++ opts
      )

    HumanTask
    |> Ash.Query.filter(instance_id == ^instance.id)
    |> Ash.read_one!(system(ctx.tenant))
  end

  defp xml(clauses, exclusions) do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <bpmn2:definitions xmlns:bpmn2="http://www.omg.org/spec/BPMN/20100524/MODEL"
                       xmlns:ash="https://github.com/lukegalea/ash_bpmn/ns">
      <bpmn2:process id="P" isExecutable="true">
        <bpmn2:startEvent id="S"><bpmn2:outgoing>F1</bpmn2:outgoing></bpmn2:startEvent>
        <bpmn2:userTask id="Review" name="Review">
          <bpmn2:extensionElements>
            <ash:taskConfig>
              <ash:candidates>#{clauses}</ash:candidates>
              <ash:exclusions>#{exclusions}</ash:exclusions>
              <ash:outcomes>
                <ash:outcome name="approved"/>
                <ash:outcome name="rejected"/>
              </ash:outcomes>
            </ash:taskConfig>
          </bpmn2:extensionElements>
          <bpmn2:incoming>F1</bpmn2:incoming>
          <bpmn2:outgoing>F2</bpmn2:outgoing>
        </bpmn2:userTask>
        <bpmn2:endEvent id="E"><bpmn2:incoming>F2</bpmn2:incoming></bpmn2:endEvent>
        <bpmn2:sequenceFlow id="F1" sourceRef="S" targetRef="Review"/>
        <bpmn2:sequenceFlow id="F2" sourceRef="Review" targetRef="E"/>
      </bpmn2:process>
    </bpmn2:definitions>
    """
  end

  # A task with no process, as `AshBpmn.Changes.RequireApproval` writes one.
  defp standalone!(ctx, key, people, attrs \\ %{}) do
    task =
      HumanTask.create!(Map.merge(%{node_id: key, name: key}, attrs), system(ctx.tenant))

    for person <- people do
      TaskCandidate.create!(
        %{task_id: task.id, principal_type: :user, principal_id: person.user.id},
        system(ctx.tenant)
      )
    end

    task
  end

  defp rows(task) do
    TaskCandidate
    |> Ash.Query.filter(task_id == ^task.id)
    |> Ash.read!(system(task.organization_id))
  end

  defp basis(task, id), do: Enum.find(rows(task), &(&1.principal_id == id)).basis

  # As a row written before rows said what named them.
  defp forget_bases!(task) do
    AshEnterprise.Repo.query!(
      "UPDATE bpmn_task_candidates SET basis = NULL WHERE task_id = $1",
      [Ecto.UUID.dump!(task.id)]
    )

    assert Enum.all?(rows(task), &is_nil(&1.basis))
    task
  end

  defp act(action, task, person, input \\ %{}) do
    HumanTask
    |> Ash.ActionInput.for_action(action, Map.put(input, :record_id, task.id),
      actor: actor(Ash.reload!(person.user, authorize?: false)),
      tenant: person.tenant
    )
    |> Ash.run_action()
  end

  defp reload(task), do: Ash.get!(HumanTask, task.id, system(task.organization_id))

  defp refused(result), do: assert({:error, %Ash.Error.Forbidden{}} = result)

  describe "a role in force when the task was created and not now" do
    for {how, ending} <- [
          {"ended", :end_role!},
          {"was revoked", :revoke},
          {"is another organization's", :move},
          {"belongs to a closed account", :close}
        ] do
      test "decides nothing through any door when it #{how}", ctx do
        open = process_task!(ctx, @role_clause)
        held = process_task!(ctx, @role_clause)
        assert {:ok, _} = act(:claim_task, held, ctx.lead)

        # The actor was built while they qualified: nothing here rests on what it carries.
        actor = actor(ctx.lead.user)
        lose!(unquote(ending), ctx)
        opts = [actor: actor, tenant: ctx.tenant]
        run = &run(&1, &2, &3, opts)

        refused(run.(:approve, open, %{}))
        refused(run.(:reject, open, %{}))
        refused(run.(:claim_task, open, %{}))
        refused(run.(:complete_task, held, %{outcome: :approved}))
        refused(run.(:approve, held, %{}))
        refused(run.(:delegate_task, held, %{delegate_to_id: ctx.second.user.id}))

        assert %{status: :open, decided_by_id: nil} = reload(open)
        assert %{status: :claimed, decided_by_id: nil} = reload(held)
        assert {:ok, _} = act(:approve, open, ctx.second)
      end
    end

    test "receives nothing", ctx do
      task = process_task!(ctx, @role_clause)
      assert {:ok, _} = act(:claim_task, task, ctx.lead)
      end_role!(ctx.second, ctx.role_id)

      assert {:error, error} =
               act(:delegate_task, task, ctx.lead, %{delegate_to_id: ctx.second.user.id})

      assert Exception.message(error) =~ "not one of this task's approvers"
      assert reload(task).assignee_id == ctx.lead.user.id
      assert {:ok, _} = act(:complete_task, task, ctx.lead, %{outcome: :approved})
    end

    test "settles nothing, and answers what it was asked as a person", ctx do
      task = standalone!(ctx, Resolution.key(), [ctx.lead])
      input = %{outcome: :failed, comment: "Checked."}
      administrator = role!(ctx.tenant, "Administrator")

      grant!(ctx.lead, administrator.id)
      end_role!(ctx.lead, administrator.id)
      refused(act(:settle, task, ctx.lead, input))

      question = standalone!(ctx, AshEnterprise.Execution.HumanInput.key(), [ctx.lead])
      assert {:ok, _} = act(:answer, question, ctx.lead, %{answer: "Yes."})
    end

    test "counts again when it is given back, and not for somebody given it later", ctx do
      task = process_task!(ctx, @role_clause)
      end_role!(ctx.lead, ctx.role_id)
      refused(act(:claim_task, task, ctx.lead))

      late = member!(ctx.admin, "Porter", [])
      grant!(late, ctx.role_id)
      assert {:error, _} = act(:claim_task, task, late)

      give_back!(ctx.lead, ctx.role_id)
      assert {:ok, _} = act(:claim_task, task, ctx.lead)
    end
  end

  defp lose!(:end_role!, ctx), do: end_role!(ctx.lead, ctx.role_id)
  defp lose!(:revoke, ctx), do: Authority.revoke_roles!(ctx.lead)
  defp lose!(:move, ctx), do: Authority.move_to!(ctx.lead, tenant!())
  defp lose!(:close, ctx), do: deactivate!(ctx.lead)

  defp run(action, task, input, opts) do
    HumanTask
    |> Ash.ActionInput.for_action(action, Map.put(input, :record_id, task.id), opts)
    |> Ash.run_action()
  end

  describe "the other clauses" do
    test "two clauses that name one person: losing one of the two is not losing the other",
         ctx do
      managed_by!(ctx.second, ctx.lead)
      clauses = @role_clause <> ~s|<ash:candidate kind="manager_of" of="subject.id"/>|
      task = process_task!(ctx, clauses, ctx.second)

      assert Enum.sort_by(basis(task, ctx.lead.user.id), & &1["kind"]) == [
               %{"kind" => "manager_of", "people" => [ctx.second.user.id]},
               %{"kind" => "role", "of" => @role}
             ]

      end_role!(ctx.lead, ctx.role_id)
      assert {:ok, _} = act(:claim_task, task, ctx.lead)

      managed_by!(ctx.second, ctx.admin)
      refused(act(:complete_task, task, ctx.lead, %{outcome: :approved}))
    end

    test "a person the record names stays named, while their account is active", ctx do
      task = process_task!(ctx, ~s|<ash:candidate kind="user" of="subject.id"/>|, ctx.lead)
      Authority.revoke_roles!(ctx.lead)
      assert {:ok, _} = act(:claim_task, task, ctx.lead)

      actor = actor(ctx.lead.user)
      deactivate!(ctx.lead)
      opts = [actor: actor, tenant: ctx.tenant]
      refused(run(:complete_task, task, %{outcome: :approved}, opts))
    end

    test "a team's member acts while they are one, with an actor that still says they are",
         ctx do
      member = member!(ctx.admin, "Porter", [])
      team = team!(ctx, [member, ctx.second])
      task = process_task!(ctx, ~s|<ash:candidate kind="team" of="#{team.id}"/>|)
      opts = [actor: actor(member.user), tenant: ctx.tenant]
      id = member.user.id

      TeamMembership
      |> Ash.Query.filter(user_id == ^id)
      |> Ash.read_one!(system(ctx.tenant))
      |> Ash.destroy!(seed(ctx.tenant))

      refused(run(:claim_task, task, %{}, opts))
      assert {:ok, _} = act(:claim_task, task, ctx.second)
    end

    test "a role held through a team names nobody and keeps nobody", ctx do
      task = process_task!(ctx, @role_clause)
      team = team!(ctx, [ctx.lead])

      Ash.create!(
        AshEnterprise.Security.TeamRole,
        %{
          team_id: team.id,
          role_id: ctx.role_id,
          scoping_business_unit_id: ctx.admin.user.owning_business_unit_id
        },
        seed(ctx.tenant)
      )

      end_role!(ctx.lead, ctx.role_id)
      refused(act(:claim_task, task, ctx.lead))
    end

    test "a fallback's reviewer acts while they hold the fallback's role", ctx do
      operator = %{name: "Platform Operator"}
      role = Ash.create!(Role, operator, seed(ctx.tenant))
      keeps = member!(ctx.admin, "Porter", [])
      for person <- [ctx.lead, keeps], do: grant!(person, role.id)

      task = process_task!(ctx, ~s|<ash:candidate kind="role" of="Nobody holds this"/>|)
      assert basis(task, keeps.user.id) == [%{"kind" => "role", "of" => "Platform Operator"}]

      end_role!(ctx.lead, role.id)
      refused(act(:claim_task, task, ctx.lead))
      assert {:ok, _} = act(:claim_task, forget_bases!(task), keeps)
    end
  end

  describe "a row that does not say what named it" do
    test "a role's holder keeps the task while the role is in force", ctx do
      task = ctx |> process_task!(@role_clause) |> forget_bases!()
      end_role!(ctx.second, ctx.role_id)

      refused(act(:claim_task, task, ctx.second))
      assert {:ok, _} = act(:claim_task, task, ctx.lead)
      assert {:ok, _} = act(:complete_task, task, ctx.lead, %{outcome: :approved})
    end

    test "a manager keeps it while they are the manager", ctx do
      managed_by!(ctx.second, ctx.lead)
      clause = ~s|<ash:candidate kind="manager_of" of="subject.id"/>|
      tasks = for _ <- 1..2, do: ctx |> process_task!(clause, ctx.second) |> forget_bases!()
      [task, later] = tasks

      assert {:ok, _} = act(:approve, task, ctx.lead)
      managed_by!(ctx.second, ctx.admin)
      refused(act(:approve, later, ctx.lead))
    end

    test "a person the record names keeps it, also beside another clause", ctx do
      user = ~s|<ash:candidate kind="user" of="subject.id"/>|
      Authority.revoke_roles!(ctx.lead)

      for clauses <- [user, user <> @role_clause] do
        task = ctx |> process_task!(clauses, ctx.lead) |> forget_bases!()
        assert {:ok, _} = act(:approve, task, ctx.lead)
      end
    end

    test "a team's member keeps it", ctx do
      team = team!(ctx, [ctx.lead])
      clause = ~s|<ash:candidate kind="team" of="#{team.id}"/>|
      task = ctx |> process_task!(clause) |> forget_bases!()
      assert {:ok, _} = act(:approve, task, ctx.lead)
    end

    test "an escalation's manager keeps it, and so does somebody the fallback named", ctx do
      manager = member!(ctx.admin, "Porter", [])
      fallback = member!(ctx.admin, "Cleaner", [])
      role = Ash.create!(Role, %{name: "Platform Operator"}, seed(ctx.tenant))
      grant!(fallback, role.id)
      managed_by!(ctx.lead, manager)

      for person <- [manager, fallback] do
        task = ctx |> process_task!(@role_clause) |> forget_bases!()
        escalated!(task, person)
        assert {:ok, _} = act(:approve, task, person)
      end

      task = ctx |> process_task!(@role_clause) |> forget_bases!()
      escalated!(task, manager)
      managed_by!(ctx.lead, ctx.admin)
      refused(act(:approve, task, manager))
    end

    test "on a task with no process: an administrator settles, and a stranger's row is refused",
         ctx do
      administrator = role!(ctx.tenant, "Administrator")
      grant!(ctx.lead, administrator.id)
      task = standalone!(ctx, Resolution.key(), [ctx.lead, ctx.second])

      refused(act(:settle, task, ctx.second, %{outcome: :failed, comment: "Checked."}))
      assert {:ok, _} = act(:settle, task, ctx.lead, %{outcome: :failed, comment: "Checked."})

      refused(act(:approve, standalone!(ctx, "no.such.key", [ctx.lead]), ctx.lead))
    end
  end

  # What an escalation writes: the candidate's row, and the event that names them.
  defp escalated!(task, person) do
    TaskCandidate.create!(
      %{task_id: task.id, principal_type: :user, principal_id: person.user.id},
      system(task.organization_id)
    )

    ProcessEvent
    |> Ash.Changeset.for_create(
      :create,
      %{
        instance_id: task.instance_id,
        task_id: task.id,
        kind: :task_escalated,
        data: %{"added" => [%{"type" => "user", "id" => person.user.id}]}
      },
      system(task.organization_id)
    )
    |> Ash.create!()
  end

  test "a row an escalation named again is still judged by what named it before", ctx do
    task = process_task!(ctx, @role_clause)
    beside = [%{}, %{"kind" => "manager_of", "people" => [ctx.second.user.id]}]
    rebase!(task, ctx.lead, beside)

    assert {:ok, _} = act(:claim_task, task, ctx.lead)
    end_role!(ctx.lead, ctx.role_id)
    refused(act(:complete_task, task, ctx.lead, %{outcome: :approved}))
  end

  defp rebase!(task, person, basis) do
    row = Enum.find(rows(task), &(&1.principal_id == person.user.id))
    Ash.destroy!(row, system(task.organization_id))

    TaskCandidate.create!(
      %{
        task_id: task.id,
        principal_type: :user,
        principal_id: person.user.id,
        basis: basis
      },
      system(task.organization_id)
    )
  end

  test "a role that cannot be read is an error, never nobody", ctx do
    clauses = [%{"kind" => "role", "of" => @role}]
    unreadable = %{tenant: "no tenant's id", subject: nil, instance: nil}

    # Opening a task goes on without the clause; asking who it names today does not.
    assert {:ok, []} = AssignmentResolver.candidates(clauses, unreadable)
    assert_raise Ash.Error.Invalid, fn -> AssignmentResolver.candidates!(clauses, unreadable) end

    manager = [%{"kind" => "manager_of", "of" => "subject.created_by_id"}]
    asked = %{unreadable | subject: %{created_by_id: "no person's id"}}
    assert {:ok, []} = AssignmentResolver.candidates(manager, asked)
    assert_raise Ash.Error.Invalid, fn -> AssignmentResolver.candidates!(manager, asked) end

    row = %{type: :user, id: ctx.lead.user.id, basis: clauses, source: :clause}

    assert_raise Ash.Error.Invalid, fn ->
      AssignmentResolver.still_candidate(
        %{principal: Map.take(row, [:type, :id]), task: nil, candidates: [row], act: :claim},
        unreadable
      )
    end
  end

  test "a question that cannot be asked refuses the act and says to try again", ctx do
    # A subject that is a module and no resource: reading it fails.
    subject = %{subject_type: to_string(AshEnterprise.Repo), subject_id: Ash.UUID.generate()}
    task = standalone!(ctx, Resolution.key(), [ctx.lead], subject)

    assert {:error, %Ash.Error.Invalid{} = error} = act(:claim_task, task, ctx.lead)
    assert Exception.message(error) =~ "could not be checked just now"
    refute Exception.message(error) =~ ctx.lead.user.id
    assert reload(task).status == :open
  end

  describe "the present holders are named again" do
    defp named(task), do: task |> rows() |> MapSet.new(& &1.principal_id)

    defp finding(task) do
      AshCompliance.Resources.Finding
      |> Ash.Query.filter(subject_type == "task_nobody_left" and subject_id == ^task.id)
      |> Ash.read!(authorize?: false)
    end

    defp exclude!(task, id) do
      AshEnterprise.Repo.query!(
        "UPDATE bpmn_human_tasks SET excluded_principal_ids = $1 WHERE id = $2",
        [[Ecto.UUID.dump!(id)], Ecto.UUID.dump!(task.id)]
      )
    end

    test "when a claim is freed: somebody given the role since can take the task", ctx do
      task = process_task!(ctx, @role_clause)
      assert {:ok, _} = act(:claim_task, task, ctx.lead)
      for person <- [ctx.lead, ctx.second], do: end_role!(person, ctx.role_id)
      late = member!(ctx.admin, "Porter", [])
      grant!(late, ctx.role_id)

      input = %{reason: "They left."}
      assert {:ok, _} = act(:release_claim, task, ctx.admin, input)
      assert basis(task, late.user.id) == [%{"kind" => "role", "of" => @role}]
      assert {:ok, _} = act(:approve, task, late)
    end

    test "when nobody is left, and never while somebody is", ctx do
      task = process_task!(ctx, @role_clause)
      late = member!(ctx.admin, "Porter", [])
      grant!(late, ctx.role_id)
      end_role!(ctx.lead, ctx.role_id)

      assert %{renewed: 0, nobody: 0, failed: 0} = CandidateRenewal.sweep(ctx.tenant)
      refute late.user.id in named(task)

      end_role!(ctx.second, ctx.role_id)
      assert %{renewed: 1, nobody: 0, failed: 0} = CandidateRenewal.sweep(ctx.tenant)
      assert late.user.id in named(task)
      assert finding(task) == []
      assert {:ok, _} = act(:claim_task, task, late)
    end

    test "somebody named for another reason before gets a row that says the new one", ctx do
      managed_by!(ctx.second, ctx.lead)
      task = process_task!(ctx, @role_clause)
      for person <- [ctx.lead, ctx.second], do: end_role!(person, ctx.role_id)
      rebase!(task, ctx.second, [%{"kind" => "manager_of", "people" => [ctx.lead.user.id]}])
      give_back!(ctx.second, ctx.role_id)

      assert %{renewed: 1} = CandidateRenewal.sweep(ctx.tenant)
      assert basis(task, ctx.second.user.id) == [%{"kind" => "role", "of" => @role}]
      assert {:ok, _} = act(:claim_task, task, ctx.second)
    end

    test "nobody the task excludes, and a finding, once, when there is nobody", ctx do
      task = process_task!(ctx, @role_clause)
      exclude!(task, ctx.second.user.id)

      end_role!(ctx.lead, ctx.role_id)
      assert %{renewed: 0, nobody: 1} = CandidateRenewal.sweep(ctx.tenant)

      assert [%{gap: "nobody_left", severity: :high} = finding] = finding(task)
      assert finding.explanation =~ "has nobody left to decide it"
      assert %{nobody: 1} = CandidateRenewal.sweep(ctx.tenant)
      assert [%{last_seen_at: seen}] = finding(task)
      assert seen == finding.last_seen_at
      refused(act(:claim_task, task, ctx.second))
    end

    test "nobody in a team the task excludes: their row is left alone, and there is a finding",
         ctx do
      team = team!(ctx, [ctx.second])
      task = process_task!(ctx, @role_clause)
      exclude!(task, team.id)
      end_role!(ctx.lead, ctx.role_id)
      before = task |> rows() |> MapSet.new(& &1.id)

      for _hour <- 1..2 do
        assert %{renewed: 0, nobody: 1, failed: 0} = CandidateRenewal.sweep(ctx.tenant)
        assert task |> rows() |> MapSet.new(& &1.id) == before
        assert [%{gap: "nobody_left"}] = finding(task)
      end

      late = member!(ctx.admin, "Porter", [])
      grant!(late, ctx.role_id)
      assert %{renewed: 1, nobody: 0} = CandidateRenewal.sweep(ctx.tenant)
      assert MapSet.size(MapSet.difference(named(task), MapSet.new([late.user.id]))) == 2
      assert {:ok, _} = act(:claim_task, task, late)
    end

    test "a task with no process, and never a question", ctx do
      resolution = standalone!(ctx, Resolution.key(), [ctx.lead])
      question = standalone!(ctx, AshEnterprise.Execution.HumanInput.key(), [ctx.lead])
      deactivate!(ctx.lead)

      assert %{renewed: 1, nobody: 1} = CandidateRenewal.sweep(ctx.tenant)
      assert ctx.admin.user.id in named(resolution)
      assert named(question) == MapSet.new([ctx.lead.user.id])
    end

    test "a claimed task whose holder cannot finish it: a successor can free it", ctx do
      task = process_task!(ctx, @role_clause)
      assert {:ok, _} = act(:claim_task, task, ctx.lead)
      for person <- [ctx.lead, ctx.second], do: end_role!(person, ctx.role_id)
      late = member!(ctx.admin, "Porter", [])
      grant!(late, ctx.role_id)
      assert {:error, _} = act(:release_claim, task, late, %{reason: "They left."})

      assert {:ok, _} = perform_job(AshEnterprise.Process.CandidateRenewalWorker, %{})

      assert reload(task).assignee_id == ctx.lead.user.id
      assert {:ok, _} = act(:release_claim, task, late, %{reason: "They left."})
    end
  end

  describe "the step's exclusions as they answer today" do
    @team_grantees ~s|<ash:exclusion who="team_grantees"/>|

    setup ctx, do: %{team: team!(ctx, [])}

    defp join!(team, person) do
      Ash.create!(
        TeamMembership,
        %{user_id: person.user.id, team_id: team.id},
        seed(person.tenant)
      )
    end

    # Somebody given the role, and then a place in the team, since the task was created.
    defp joined!(ctx) do
      late = member!(ctx.admin, "Porter", [])
      grant!(late, ctx.role_id)
      join!(ctx.team, late)
      late
    end

    defp end_roles!(ctx),
      do: for(person <- [ctx.lead, ctx.second], do: end_role!(person, ctx.role_id))

    # Reading memberships fails for this connection alone: a temporary table hides the real one.
    defp hide_memberships! do
      AshEnterprise.Repo.query!("CREATE TEMP TABLE team_memberships (unreadable int)")
    end

    test "an hourly renewal names nobody they leave out, and files the finding", ctx do
      task = process_task!(ctx, @role_clause, ctx.team, @team_grantees)
      late = joined!(ctx)
      end_roles!(ctx)

      assert %{renewed: 0, nobody: 1, failed: 0} = CandidateRenewal.sweep(ctx.tenant)
      refute late.user.id in named(task)
      assert [%{gap: "nobody_left"}] = finding(task)
      refused(act(:approve, task, late))
    end

    test "nor the subject's manager of now", ctx do
      subject = member!(ctx.admin, "Night desk", [])
      late = member!(ctx.admin, "Porter", [])
      grant!(late, ctx.role_id)
      end_role!(late, ctx.role_id)

      exclusion = ~s|<ash:exclusion who="subject.manager_id"/>|
      task = process_task!(ctx, @role_clause, subject, exclusion)
      managed_by!(subject, late)
      give_back!(late, ctx.role_id)
      end_roles!(ctx)

      assert %{renewed: 0, nobody: 1} = CandidateRenewal.sweep(ctx.tenant)
      refute late.user.id in named(task)
    end

    test "nor the fallback's people", ctx do
      operator = member!(ctx.admin, "Platform Operator", [])
      task = process_task!(ctx, @role_clause, ctx.team, @team_grantees)
      join!(ctx.team, operator)
      end_roles!(ctx)

      assert %{renewed: 0, nobody: 1} = CandidateRenewal.sweep(ctx.tenant)
      refute operator.user.id in named(task)
    end

    test "freeing a claim names the others and nobody they leave out", ctx do
      task = process_task!(ctx, @role_clause, ctx.team, @team_grantees)
      assert {:ok, _} = act(:claim_task, task, ctx.lead)
      late = joined!(ctx)
      other = member!(ctx.admin, "Night desk", [])
      grant!(other, ctx.role_id)
      end_roles!(ctx)

      assert {:ok, _} = act(:release_claim, task, ctx.admin, %{reason: "They left."})
      assert other.user.id in named(task)
      refute late.user.id in named(task)
      refused(act(:approve, task, late))
      assert {:ok, _} = act(:approve, task, other)
    end

    test "a candidate they leave out since the task was created acts no more", ctx do
      task = process_task!(ctx, @role_clause, ctx.team, @team_grantees)
      assert {:ok, _} = act(:claim_task, task, ctx.lead)
      for person <- [ctx.lead, ctx.second], do: join!(ctx.team, person)

      refused(act(:approve, task, ctx.lead))
      assert {:error, _} = act(:release_claim, task, ctx.second, %{reason: "They joined."})
      assert {:ok, _} = act(:release_claim, task, ctx.admin, %{reason: "They joined."})
      refused(act(:claim_task, task, ctx.second))
    end

    test "an administrator they leave out frees nothing", ctx do
      task = process_task!(ctx, @role_clause, ctx.team, @team_grantees)
      assert {:ok, _} = act(:claim_task, task, ctx.lead)
      end_roles!(ctx)
      join!(ctx.team, ctx.admin)

      assert {:error, _} = act(:release_claim, task, ctx.admin, %{reason: "They left."})
      assert reload(task).status == :claimed
    end

    test "ones that cannot be read name nobody and admit nobody", ctx do
      task = process_task!(ctx, @role_clause, ctx.team, @team_grantees)
      waiting = process_task!(ctx, @role_clause, ctx.team, @team_grantees)
      assert {:ok, _} = act(:claim_task, task, ctx.lead)
      late = member!(ctx.admin, "Porter", [])
      grant!(late, ctx.role_id)
      end_role!(ctx.lead, ctx.role_id)
      before = {named(task), named(waiting)}
      second = %{type: :user, id: ctx.second.user.id}
      admin = %{type: :user, id: ctx.admin.user.id}

      assert CandidateStanding.standing(waiting, second, :claim) == :qualifies
      assert CandidateStanding.admits?(task, admin)
      hide_memberships!()
      assert CandidateStanding.standing(waiting, second, :claim) == :unknown
      refute CandidateStanding.admits?(task, admin)
      assert_raise Ash.Error.Unknown, fn -> CandidateRenewal.renew(reload(task)) end

      end_role!(ctx.second, ctx.role_id)
      # Nobody could be asked about, so neither task counts as having nobody left.
      assert %{renewed: 0, nobody: 0, failed: 0} = CandidateRenewal.sweep(ctx.tenant)
      assert {named(task), named(waiting)} == before
      assert finding(task) == []
    end
  end

  describe "a claim whose holder no longer qualifies" do
    setup ctx do
      task = process_task!(ctx, @role_clause)
      assert {:ok, _} = act(:claim_task, task, ctx.lead)
      %{task: task}
    end

    defp to_release(person) do
      opts = [actor: actor(person.user), tenant: person.tenant]
      HumanTask |> Ash.Query.for_read(:to_release, %{}, opts) |> Ash.read!() |> Enum.map(& &1.id)
    end

    defp destroy_all!(query, tenant) do
      query
      |> Ash.read!(system(tenant))
      |> Enum.each(&Ash.destroy!(&1, actor: SystemActor.process(), tenant: tenant))
    end

    defp free(task, person, reason \\ "They left the clinic."),
      do: act(:release_claim, task, person, %{reason: reason})

    test "is freed by another candidate, who can then take it, and the reason is kept", ctx do
      end_role!(ctx.lead, ctx.role_id)
      assert to_release(ctx.second) == [ctx.task.id]
      assert {:ok, _} = free(ctx.task, ctx.second)

      assert %{status: :open, assignee_id: nil} = reload(ctx.task)
      assert to_release(ctx.second) == []

      task_id = ctx.task.id

      assert [event] =
               ProcessEvent
               |> Ash.Query.filter(task_id == ^task_id and kind == :task_released)
               |> Ash.read!(system(ctx.tenant))

      assert event.data == %{
               "reason" => "They left the clinic.",
               "released_by_id" => ctx.second.user.id,
               "from_type" => "user",
               "from_id" => ctx.lead.user.id
             }

      refused(act(:claim_task, ctx.task, ctx.lead))
      assert {:ok, _} = act(:approve, ctx.task, ctx.second)
    end

    test "is freed by an administrator, whose role assigns tasks", ctx do
      end_role!(ctx.lead, ctx.role_id)
      assert to_release(ctx.admin) == [ctx.task.id]
      assert {:ok, _} = free(ctx.task, ctx.admin)
      assert {:error, _} = act(:claim_task, ctx.task, ctx.admin)
    end

    test "is nobody's to free while the holder qualifies", ctx do
      for person <- [ctx.second, ctx.admin, ctx.lead] do
        assert to_release(person) == []
        assert {:error, _} = free(ctx.task, person)
      end

      assert reload(ctx.task).assignee_id == ctx.lead.user.id
    end

    test "is free to take only when the holder's own decision is refused", ctx do
      # The holder's row is gone: the engine lets a holder act without one, this host does not.
      lead_id = ctx.lead.user.id
      TaskCandidate |> Ash.Query.filter(principal_id == ^lead_id) |> destroy_all!(ctx.tenant)
      refused(act(:approve, ctx.task, ctx.lead))
      assert to_release(ctx.second) == [ctx.task.id]

      # A member of a team the task names: the person qualifies through the team alone.
      member = member!(ctx.admin, "Porter", [])
      team = team!(ctx, [member, ctx.second])
      task = process_task!(ctx, ~s|<ash:candidate kind="team" of="#{team.id}"/>|)
      assert {:ok, _} = act(:claim_task, task, member)
      refute task.id in to_release(ctx.second)
      assert {:error, _} = free(task, ctx.second)
      assert {:ok, _} = act(:approve, task, member)
    end

    test "is not freed by the holder, by a candidate who no longer qualifies, or by a stranger",
         ctx do
      stranger = member!(ctx.admin, "Porter", [])
      for person <- [ctx.lead, ctx.second], do: end_role!(person, ctx.role_id)

      for person <- [ctx.lead, ctx.second, stranger] do
        assert to_release(person) == []
        assert {:error, _} = free(ctx.task, person)
      end

      assert reload(ctx.task).status == :claimed
    end

    test "is not freed when nobody can tell whether the holder qualifies", ctx do
      subject = %{subject_type: to_string(AshEnterprise.Repo), subject_id: Ash.UUID.generate()}
      task = standalone!(ctx, Resolution.key(), [ctx.lead], subject)

      AshEnterprise.Repo.query!(
        "UPDATE bpmn_human_tasks SET status = 'claimed', assignee_type = 'user', " <>
          "assignee_id = $1 WHERE id = $2",
        [Ecto.UUID.dump!(ctx.lead.user.id), Ecto.UUID.dump!(task.id)]
      )

      assert to_release(ctx.admin) == []
      assert {:error, _} = free(task, ctx.admin)
      refute CandidateRenewal.nobody_left?(reload(task))
    end

    test "is not freed by somebody the task excludes, whatever their role", ctx do
      end_role!(ctx.lead, ctx.role_id)

      for person <- [ctx.second, ctx.admin] do
        AshEnterprise.Repo.query!(
          "UPDATE bpmn_human_tasks SET excluded_principal_ids = $1 WHERE id = $2",
          [[Ecto.UUID.dump!(person.user.id)], Ecto.UUID.dump!(ctx.task.id)]
        )

        assert to_release(person) == []
        assert {:error, _} = free(ctx.task, person)
      end

      assert reload(ctx.task).status == :claimed
    end

    test "is no system actor's to free, and needs a reason", ctx do
      end_role!(ctx.lead, ctx.role_id)
      opts = [actor: SystemActor.process(), tenant: ctx.tenant]
      assert {:error, _} = run(:release_claim, ctx.task, %{reason: "Tidy."}, opts)
      assert {:error, %Ash.Error.Invalid{}} = free(ctx.task, ctx.second, "  ")
      assert reload(ctx.task).status == :claimed
    end
  end
end
