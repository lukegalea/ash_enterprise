defmodule AshEnterprise.Durability.CandidateStandingTest do
  @moduledoc """
  An act on a human task and the end of what qualified the person for it happen one after the
  other (`AshEnterprise.Process.CandidateStanding`): an act that begins while the end is being
  written waits for it and is refused.
  """

  # async: false: the durability tier commits to one shared database, without the sandbox.
  use AshEnterprise.DurabilityCase, async: false

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3]

  require Ash.Query

  alias AshEnterprise.Bpmn.{HumanTask, TaskCandidate}
  alias AshEnterprise.Execution.Resolution
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Repo
  alias AshEnterprise.Security.{ActorContext, UserRole}

  setup do
    admin = tenant!()
    system = [authorize?: false, tenant: admin.tenant]
    lead = member!(admin, "Clinic lead", [])
    id = lead.user.id

    task = HumanTask.create!(%{node_id: Resolution.key(), name: "Settle"}, system)

    candidate!(task, lead, "Clinic lead", system)

    assignment = UserRole |> Ash.Query.filter(user_id == ^id) |> Ash.read_one!(system)
    %{admin: admin, lead: lead, task: task, assignment: assignment, system: system}
  end

  defp candidate!(task, person, role, system) do
    TaskCandidate.create!(
      %{
        task_id: task.id,
        principal_type: :user,
        principal_id: person.user.id,
        basis: [%{"kind" => "role", "of" => role}]
      },
      system
    )
  end

  defp claim(ctx), do: run(ctx.lead, :claim_task, %{record_id: ctx.task.id})

  # The person's session as it is before the other write: it was told of the task.
  defp run(person, action, input) do
    opts = [actor: session(person), tenant: person.tenant]
    fn -> HumanTask |> Ash.ActionInput.for_action(action, input, opts) |> Ash.run_action() end
  end

  defp session(%{user: user, tenant: tenant}),
    do: ActorContext.attach(user, ActorContext.build(user, tenant: tenant))

  defp set_end!(ctx, assignment, valid_until) do
    Ash.update!(assignment, %{valid_until: valid_until},
      action: :set_valid_until,
      actor: SystemActor.seed(),
      tenant: ctx.lead.tenant
    )
  end

  defp untouched(ctx) do
    task = Ash.get!(HumanTask, ctx.task.id, ctx.system)
    assert {task.status, task.assignee_id} == {:open, nil}
  end

  test "a role's end that is being written", ctx do
    ended =
      before_commit(
        fn ->
          {:ok, set_end!(ctx, ctx.assignment, DateTime.add(DateTime.utc_now(), -1, :second))}
        end,
        claim(ctx)
      )

    assert {:error, %Ash.Error.Forbidden{}} = ended
    untouched(ctx)
  end

  test "an account's closure that is being written", ctx do
    closed =
      before_commit(
        fn ->
          ctx.lead.user
          |> Ash.Changeset.for_update(:deactivate, %{}, authorize?: false)
          |> Ash.update()
        end,
        claim(ctx)
      )

    assert {:error, %Ash.Error.Forbidden{}} = closed
    untouched(ctx)
  end

  # A data fix is no action and takes no audit lock of the tenant's: only the share lock on the
  # assignment makes the act wait.
  test "an end written past the actions", ctx do
    ended =
      before_commit(
        fn ->
          Repo.query(
            "UPDATE user_roles SET valid_until = now() - interval '1 second' WHERE id = $1",
            [Ecto.UUID.dump!(ctx.assignment.id)]
          )
        end,
        claim(ctx)
      )

    assert {:error, %Ash.Error.Forbidden{}} = ended
    untouched(ctx)
  end

  test "a claim is not freed while its holder is given the role back", ctx do
    assert {:ok, _} = claim(ctx).()
    now = DateTime.utc_now()
    ended = set_end!(ctx, ctx.assignment, DateTime.add(now, -1, :second))

    freed =
      before_commit(
        fn -> {:ok, set_end!(ctx, ended, nil)} end,
        run(ctx.admin, :release_claim, %{record_id: ctx.task.id, reason: "They left."})
      )

    assert {:error, _} = freed
    assert %{status: :claimed} = Ash.get!(HumanTask, ctx.task.id, ctx.system)
  end

  test "a claim made after the first release is not freed by a second one", ctx do
    next = member!(ctx.admin, "Ward lead", [])
    candidate!(ctx.task, next, "Ward lead", ctx.system)
    assert {:ok, _} = claim(ctx).()
    set_end!(ctx, ctx.assignment, DateTime.add(DateTime.utc_now(), -1, :second))
    release = %{record_id: ctx.task.id, reason: "They left."}

    freed =
      before_commit(
        fn ->
          {:ok, _} = run(ctx.admin, :release_claim, release).()
          run(next, :claim_task, %{record_id: ctx.task.id}).()
        end,
        run(ctx.admin, :release_claim, release)
      )

    assert {:error, _} = freed
    task = Ash.get!(HumanTask, ctx.task.id, ctx.system)
    assert {task.status, task.assignee_id} == {:claimed, next.user.id}
  end

  test "and an act that nothing ends goes through", ctx do
    assert {:ok, _} = claim(ctx).()
  end
end
