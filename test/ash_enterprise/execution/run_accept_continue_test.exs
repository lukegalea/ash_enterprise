defmodule AshEnterprise.Execution.RunAcceptContinueTest do
  @moduledoc """
  Who may accept a completed run and carry on from one that ended, and who may resume one
  parked for a person (`AshEnterprise.Execution.Run`, ADR 0056): whoever may resume a run, and
  nothing that is not a person.

  What either action writes is the package's (`AshAgent.Run`); the sealing of a continuation
  is this host's.
  """

  # async: false: `in_zone!/0` writes the node-global application environment, and the scripted
  # model is one named process.
  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.Execution.Runs
  import Ecto.Query, only: [from: 2]

  alias AshEnterprise.Attention.Sources
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.{Run, Step}
  alias AshEnterprise.Platform.{AutomationPrincipal, SystemActor}
  alias AshEnterprise.Repo
  alias AshEnterprise.Test.DailyFixtures
  alias AshEnterprise.Test.Execution.Authority

  @digest "sha256:synthetic"
  @note "SYNTHETIC: cover the expired licences too."

  setup do
    in_zone!()
    clinic = clinic!()
    published!(clinic)
    Authority.start_grant!(clinic.admin, clinic.admin, agent())

    script!([{:text, ~s({"recorded": 0})}])
    {:ok, run} = start(clinic.nurse)
    :completed = step!(run)
    %{clinic: clinic, run: run(run)}
  end

  defp as(member), do: [actor: member.actor, tenant: member.tenant]

  defp accept(run, opts), do: Execution.accept_agent_run(run.id, @digest, opts)
  defp continue(run, opts), do: Execution.continue_agent_run(run.id, @note, opts)

  # A colleague whose role grants each verb on runs at its depth, and who may start the agent.
  defp holder!(%{admin: admin}, verbs) do
    grants = for {verb, depth} <- verbs, do: {Run, verb, depth}
    member = DailyFixtures.member!(admin, "Holder #{System.unique_integer([:positive])}", grants)
    Authority.start_grant!(admin, member, agent())
    member
  end

  defp refused(result) do
    assert {:error, error} = result
    Exception.message(error)
  end

  defp continuations(run) do
    Repo.all(
      from(r in "exec_agent_runs",
        where: r.continued_from_id == type(^run.id, Ecto.UUID),
        select: type(r.id, Ecto.UUID)
      )
    )
  end

  # Parked as `record_step` leaves a run its runtime parked. This host's runtime parks none.
  defp parked!(run) do
    {1, _} =
      Repo.update_all(from(r in "exec_agent_runs", where: r.id == type(^run.id, Ecto.UUID)),
        set: [
          status: "waiting",
          blocked_on: "needs_person",
          blocked_reason: "SYNTHETIC: the licence register is missing",
          park_kind: "environment_broken",
          parked_at: DateTime.utc_now(),
          park_count: 1
        ]
      )

    run(run)
  end

  describe "a person who may resume the run" do
    test "accepts it once, by the digest of what they read", %{clinic: clinic, run: run} do
      admin_id = clinic.admin.user.id

      assert {:ok, accepted} = accept(run, as(clinic.admin))
      assert accepted.accepted_digest == @digest
      assert %{"type" => "person", "id" => ^admin_id} = accepted.accepted_by
      assert {accepted.status, accepted.verdict} == {:completed, run.verdict}

      assert refused(accept(run, as(clinic.approver))) =~ "accepted already"
    end

    test "carries on from it in a run of their own", %{clinic: clinic, run: run} do
      assert {:ok, next} = continue(run, as(clinic.admin))

      assert next.continued_from_id == run.id
      assert next.owner_id == clinic.admin.user.id
      assert next.status == :queued
      assert %{status: :completed, accepted_at: nil} = run(run)
      assert [{1, :user}, {2, :assistant}, {3, :user}] = journal(next)

      # The conversation is a copy of the one it continues, so it is erased with that one,
      # not with what the person continuing it is asked about.
      assert next.erasure_scope_id == run.erasure_scope_id

      assert refused(continue(run, as(clinic.admin))) =~ "continued already"
      assert continuations(run) == [next.id]
    end

    test "needs the agent's start grant to carry on, as to start it", ctx do
      assert refused(continue(ctx.run, as(ctx.clinic.approver))) != ""
      assert continuations(ctx.run) == []
    end

    test "says so in the audit log, without the note", %{clinic: clinic, run: run} do
      require Ash.Query
      {:ok, next} = continue(run, as(clinic.admin))
      {:ok, _accepted} = accept(run, as(clinic.admin))
      ids = [run.id, next.id]

      events =
        AshEnterprise.Audit.EventLog
        |> Ash.Query.filter(record_id in ^ids and action in [:accept, :continue])
        |> Ash.read!(authorize?: false)

      assert events |> Enum.map(&{&1.action, &1.user_id}) |> Enum.sort() == [
               {:accept, clinic.admin.user.id},
               {:continue, clinic.admin.user.id}
             ]

      refute inspect(events, limit: :infinity, printable_limit: :infinity) =~ @note
    end
  end

  describe "a person who may not resume the run" do
    test "having started it is not enough", %{clinic: clinic, run: run} do
      assert {:ok, _readable} = Execution.get_agent_run(run.id, as(clinic.nurse))
      assert {:error, %Ash.Error.Forbidden{}} = accept(run, as(clinic.nurse))
      assert {:error, %Ash.Error.Forbidden{}} = continue(run, as(clinic.nurse))
      assert %{accepted_at: nil} = run(run)
      assert continuations(run) == []
    end

    test "a role that reads and creates runs carries on none", %{clinic: clinic, run: run} do
      creator = holder!(clinic, read: :global, create: :global)
      assert {:error, %Ash.Error.Forbidden{}} = accept(run, as(creator))
      assert {:error, %Ash.Error.Forbidden{}} = continue(run, as(creator))
      assert continuations(run) == []

      writer = holder!(clinic, read: :global, create: :global, write: :global)
      assert {:ok, _next} = continue(run, as(writer))
    end

    test "a role over their own runs does not reach another's", %{clinic: clinic, run: run} do
      member = holder!(clinic, read: :global, create: :global, write: :basic)
      assert {:error, _not_theirs} = accept(run, as(member))
      assert {:error, %Ash.Error.Forbidden{}} = continue(run, as(member))
      assert continuations(run) == []
    end

    test "nobody in another tenant, who is told it does not exist", %{run: run} do
      other = clinic!()
      assert refused(accept(run, as(other.admin))) =~ "not found"
      assert refused(continue(run, as(other.admin))) =~ "no such run"
      assert continuations(run) == []
    end
  end

  describe "nothing that is not a person" do
    test "no machinery, with every grant it has", %{clinic: %{admin: admin}, run: run} do
      engines = SystemActor.all()
      assert SystemActor.oban() in engines

      for engine <- engines, opts = [actor: engine, tenant: admin.tenant] do
        assert {:error, %Ash.Error.Forbidden{}} = accept(run, opts)
        assert {:error, _refused} = continue(run, opts)
      end

      assert %{accepted_at: nil} = run(run)
      assert continuations(run) == []
    end

    test "no agent, though it carries an administrator's grants", %{clinic: clinic, run: run} do
      %{admin: admin} = clinic
      starting = AutomationPrincipal.start(admin.actor, :evidence_admitter, agent())

      as_agent = [
        [actor: starting, tenant: admin.tenant],
        # What a tool call of a run, and an executing invocation, carry.
        as(admin) ++ [context: %{shared: %{ash_agent: %{run_id: run.id}}}],
        as(admin) ++ [context: %{shared: %{ash_agent: %{invocation_id: Ash.UUID.generate()}}}]
      ]

      for opts <- as_agent do
        assert refused(accept(run, opts)) =~ "only a person"
        assert refused(continue(run, opts)) =~ "only a person"
      end

      assert %{accepted_at: nil} = run(run)
      assert continuations(run) == []
    end
  end

  describe "a run's journal" do
    test "takes nothing from a person outside an act on that run", %{clinic: clinic, run: run} do
      {:ok, other} = start(clinic.nurse)
      step = %{run_id: run.id, seq: 9, role: :user, parts: [%{"type" => "text", "text" => "x"}]}
      admin = as(clinic.admin)

      append = fn step, opts ->
        Step |> Ash.Changeset.for_create(:append, step, opts) |> Ash.create()
      end

      handed = fn run -> admin ++ [context: %{ash_agent: %{run: run}}] end

      assert refused(append.(step, admin)) =~ "only its run appends a step"
      assert refused(append.(step, handed.(other))) =~ "is not the run recording it"
      assert {:error, %Ash.Error.Forbidden{}} = append.(%{step | role: :assistant}, handed.(run))

      starting = AutomationPrincipal.start(clinic.admin.actor, :evidence_admitter, agent())

      assert {:error, %Ash.Error.Forbidden{}} =
               append.(step, Keyword.put(handed.(run), :actor, starting))
    end
  end

  describe "a run parked for a person" do
    setup %{clinic: clinic} do
      {:ok, run} = start(clinic.nurse)
      %{parked: parked!(run)}
    end

    test "goes on when a person who may resume it does, with their note", ctx do
      %{clinic: clinic, parked: parked} = ctx

      assert {:error, %Ash.Error.Forbidden{}} =
               Execution.resume_agent_run(parked.id, %{note: @note}, as(clinic.nurse))

      for engine <- SystemActor.all() do
        assert {:error, %Ash.Error.Forbidden{}} =
                 Execution.resume_agent_run(parked.id, actor: engine, tenant: clinic.tenant)
      end

      assert {:ok, resumed} =
               Execution.resume_agent_run(parked.id, %{note: @note}, as(clinic.admin))

      assert {resumed.status, resumed.blocked_on, resumed.blocked_reason} == {:queued, nil, nil}
      assert List.last(journal(resumed)) |> elem(1) == :user
    end

    test "is an open item for who may read it, and says nothing of why", ctx do
      opts = as(ctx.clinic.admin)
      id = ctx.parked.id

      assert [row] =
               :unacked |> Sources.Runs.query(opts) |> Ash.read!() |> Enum.filter(&(&1.id == id))

      item = Sources.Runs.item(row, ctx.clinic.admin.actor, true)
      assert item.state == :open
      assert item.title == "An agent run has stopped until a person puts something right"
    end
  end
end
