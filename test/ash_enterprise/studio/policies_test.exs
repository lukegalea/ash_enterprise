defmodule AshEnterprise.Studio.PoliciesTest do
  @moduledoc """
  Who reaches the studio's rows (C1 task 2), on synthetic data: a session's owner (a
  member with no role), a reviewer (the tenant's Administrator), a stranger (another
  member with no role) and another tenant's Administrator.

  Sessions are owner-only, even to the Administrator. Artifacts are the owner's, and a
  reviewer reaches them by a role grant. A proposal is its submitter's to read and the
  reviewer's to decide. A published surface is shown to its audience.
  """

  use AshEnterprise.DataCase, async: false

  alias AshEnterprise.Security.{Role, UserRole}
  alias AshEnterprise.Studio.{Artifact, Proposal, PublishedSurface, Session}
  alias AshEnterprise.Test.AssistantFixtures, as: F

  @envelope %{"max_turns" => 10, "token_budget" => 20_000, "max_artifacts" => 3}

  setup do
    reviewer = F.tenant!()
    owner = F.colleague!(reviewer)
    stranger = F.colleague!(reviewer)
    other = F.tenant!()

    %{reviewer: reviewer, owner: owner, stranger: stranger, other: other}
  end

  defp opts(who), do: [actor: who.actor, tenant: who.tenant]

  defp run(resource, action, args, who) do
    resource
    |> Ash.ActionInput.for_action(action, args, opts(who))
    |> Ash.run_action()
  end

  defp open!(who, title \\ "SYNTHETIC studio session") do
    Session |> Ash.Changeset.for_create(:open, %{title: title}, opts(who)) |> Ash.create!()
  end

  defp propose!(who, session, goal \\ "SYNTHETIC: a board of open tasks") do
    {:ok, session} =
      run(
        Session,
        :propose_goal_mine,
        %{record_id: session.id, goal: goal, envelope: @envelope},
        who
      )

    session
  end

  defp approve(who, session),
    do:
      run(
        Session,
        :approve_goal_mine,
        %{
          record_id: session.id,
          goal_digest: AshStudio.Goal.digest(session.goal, session.envelope)
        },
        who
      )

  defp active!(who) do
    session = propose!(who, open!(who))
    {:ok, session} = approve(who, session)
    session
  end

  defp draft(who, session, key \\ "studio.tasks-board") do
    Artifact
    |> Ash.Changeset.for_create(
      :draft,
      %{
        session_id: session.id,
        type: :surface,
        key: key,
        spec: ~s({"spec":{},"spec_format":1}),
        fingerprint: "sha256:" <> String.duplicate("0", 64)
      },
      opts(who)
    )
    |> Ash.create()
  end

  defp ids(rows), do: rows |> Enum.map(& &1.id) |> Enum.sort()

  describe "sessions are their owner's alone" do
    test "the owner opens, reads and starts one; nobody else reads it", ctx do
      session = open!(ctx.owner)
      assert session.owner_id == ctx.owner.user.id
      assert session.status == :drafting_goal

      assert ids(Ash.read!(Session, opts(ctx.owner))) == [session.id]
      assert ids(Ash.read!(Session, Keyword.put(opts(ctx.owner), :action, :mine))) == [session.id]

      # Owner-only: even the tenant's Administrator reads only their own.
      assert Ash.read!(Session, opts(ctx.reviewer)) == []
      assert Ash.read!(Session, opts(ctx.stranger)) == []
      assert Ash.read!(Session, opts(ctx.other)) == []

      assert {:error, _} = Ash.get(Session, session.id, opts(ctx.reviewer))

      # Another tenant's actor naming this tenant reads nothing in it.
      assert {:ok, []} = Ash.read(Session, actor: ctx.other.actor, tenant: ctx.owner.tenant)
    end

    test "the goal is approved by its digest, by the owner only", ctx do
      session = propose!(ctx.owner, open!(ctx.owner))
      assert session.envelope == @envelope

      for who <- [ctx.reviewer, ctx.stranger] do
        assert {:error, _} = approve(who, session)
      end

      assert {:error, _} =
               run(
                 Session,
                 :approve_goal_mine,
                 %{
                   record_id: session.id,
                   goal_digest: AshStudio.Goal.digest("another goal", @envelope)
                 },
                 ctx.owner
               )

      assert {:ok, %Session{status: :active, goal_approved_at: %DateTime{}}} =
               approve(ctx.owner, session)
    end

    test "a re-proposed goal waits for approval again; a closed session is done", ctx do
      session = active!(ctx.owner)
      session = propose!(ctx.owner, session, "SYNTHETIC: a calendar instead")
      assert session.status == :drafting_goal

      assert {:error, _} = run(Session, :close_mine, %{record_id: session.id}, ctx.stranger)

      assert {:ok, %Session{status: :closed}} =
               run(Session, :close_mine, %{record_id: session.id}, ctx.owner)

      assert {:error, _} = run(Session, :close_mine, %{record_id: session.id}, ctx.owner)
    end
  end

  describe "artifacts" do
    test "are drafted only into the actor's own active session", ctx do
      drafting = open!(ctx.owner)
      assert {:error, %Ash.Error.Invalid{}} = draft(ctx.owner, drafting)

      session = active!(ctx.owner)
      assert {:ok, artifact} = draft(ctx.owner, session)
      assert artifact.owner_id == ctx.owner.user.id

      # Not their session: no such session, whatever grants they hold.
      for who <- [ctx.stranger, ctx.reviewer] do
        assert {:error, %Ash.Error.Invalid{}} = draft(who, session, "studio.other-board")
      end
    end

    test "are read by their owner and a reviewer, never a stranger or another tenant", ctx do
      {:ok, artifact} = draft(ctx.owner, active!(ctx.owner))

      assert ids(Ash.read!(Artifact, opts(ctx.owner))) == [artifact.id]
      assert ids(Ash.read!(Artifact, opts(ctx.reviewer))) == [artifact.id]
      assert Ash.read!(Artifact, opts(ctx.stranger)) == []
      assert Ash.read!(Artifact, opts(ctx.other)) == []
    end

    test "are revised and discarded by their owner only", ctx do
      {:ok, artifact} = draft(ctx.owner, active!(ctx.owner))
      revised = %{record_id: artifact.id, fingerprint: "sha256:" <> String.duplicate("1", 64)}

      assert {:error, _} = run(Artifact, :revise_mine, revised, ctx.stranger)

      assert {:ok, %Artifact{fingerprint: "sha256:1" <> _}} =
               run(Artifact, :revise_mine, revised, ctx.owner)

      assert {:error, _} = run(Artifact, :discard_mine, %{record_id: artifact.id}, ctx.stranger)

      assert {:ok, %Artifact{status: :discarded}} =
               run(Artifact, :discard_mine, %{record_id: artifact.id}, ctx.owner)
    end
  end

  describe "proposals" do
    setup ctx do
      session = active!(ctx.owner)
      {:ok, artifact} = draft(ctx.owner, session)
      %{session: session, artifact: artifact}
    end

    defp submit(who, session, artifacts),
      do:
        run(
          Proposal,
          :submit_mine,
          %{
            session_id: session.id,
            title: "SYNTHETIC: tasks board",
            artifact_ids: Enum.map(artifacts, & &1.id)
          },
          who
        )

    test "a stranger cannot submit another's session", ctx do
      assert {:error, _} = submit(ctx.stranger, ctx.session, [ctx.artifact])
      assert {:error, _} = submit(ctx.reviewer, ctx.session, [ctx.artifact])
      assert Ash.read!(Proposal, opts(ctx.reviewer)) == []
    end

    test "the submitter and a reviewer read it; nobody else does", ctx do
      assert {:ok, proposal} = submit(ctx.owner, ctx.session, [ctx.artifact])
      assert proposal.submitted_by_id == ctx.owner.user.id
      assert Ash.get!(Session, ctx.session.id, opts(ctx.owner)).status == :proposed
      assert Ash.get!(Artifact, ctx.artifact.id, opts(ctx.owner)).status == :proposed

      assert ids(Ash.read!(Proposal, opts(ctx.owner))) == [proposal.id]
      assert ids(Ash.read!(Proposal, opts(ctx.reviewer))) == [proposal.id]
      assert Ash.read!(Proposal, opts(ctx.stranger)) == []
      assert Ash.read!(Proposal, opts(ctx.other)) == []
    end

    test "a reviewer decides it; the submitter without a grant cannot", ctx do
      {:ok, proposal} = submit(ctx.owner, ctx.session, [ctx.artifact])

      assert {:error, %Ash.Error.Forbidden{}} =
               proposal
               |> Ash.Changeset.for_update(:approve, %{}, opts(ctx.owner))
               |> Ash.update()

      assert {:ok, %Proposal{status: :approved} = approved} =
               proposal
               |> Ash.Changeset.for_update(:approve, %{}, opts(ctx.reviewer))
               |> Ash.update()

      assert approved.decided_by_id == ctx.reviewer.user.id
    end
  end

  describe "published surfaces" do
    defp published!(ctx, key, audience) do
      PublishedSurface
      |> Ash.Changeset.for_create(
        :publish,
        %{
          key: key,
          title: "SYNTHETIC #{key}",
          spec: ~s({"spec":{},"spec_format":1}),
          fingerprint: "sha256:" <> String.duplicate("2", 64),
          audience: audience
        },
        actor: ctx.reviewer.actor,
        tenant: ctx.reviewer.tenant,
        authorize?: false
      )
      |> Ash.create!()
    end

    defp member_with_role!(ctx) do
      role =
        Role
        |> Ash.Changeset.for_create(:create, %{name: "SYNTHETIC studio viewer"},
          tenant: ctx.reviewer.tenant,
          authorize?: false
        )
        |> Ash.create!()

      member = F.colleague!(ctx.reviewer)

      UserRole
      |> Ash.Changeset.for_create(
        :assign,
        %{
          user_id: member.user.id,
          role_id: role.id,
          scoping_business_unit_id: ctx.reviewer.business_unit.id
        },
        tenant: ctx.reviewer.tenant,
        authorize?: false
      )
      |> Ash.create!()

      {role, %{member | actor: F.actor(member.user, member.tenant)}}
    end

    test "are shown to their audience: every member, or the roles they name", ctx do
      {role, member} = member_with_role!(ctx)

      everyone = published!(ctx, "studio.everyone", [])
      viewers = published!(ctx, "studio.viewers", [role.id])

      assert ids(Ash.read!(PublishedSurface, opts(ctx.stranger))) == [everyone.id]
      assert ids(Ash.read!(PublishedSurface, opts(member))) == ids([everyone, viewers])
      assert ids(Ash.read!(PublishedSurface, opts(ctx.reviewer))) == ids([everyone, viewers])
      assert Ash.read!(PublishedSurface, opts(ctx.other)) == []
    end

    test "are published from a merge, never directly", ctx do
      for who <- [ctx.reviewer, ctx.owner] do
        assert {:error, %Ash.Error.Forbidden{}} =
                 PublishedSurface
                 |> Ash.Changeset.for_create(
                   :publish,
                   %{
                     key: "studio.direct",
                     title: "SYNTHETIC direct",
                     spec: "{}",
                     fingerprint: "sha256:" <> String.duplicate("3", 64)
                   },
                   opts(who)
                 )
                 |> Ash.create()
      end
    end
  end
end
