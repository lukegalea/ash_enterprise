defmodule AshEnterprise.Promotion.PlatformOperatorTest do
  @moduledoc """
  A slot serves the whole host, so switching it, switching it back and releasing what it
  served before are the platform operator's (`AshEnterprise.Security.Checks.SlotOperator`).
  Each kind of person meets each way in: the action, a bulk update and a form as the generic
  screens make them, the chat verbs, and a governed request. SYNTHETIC data only.
  """

  # Serial: the pointer of each slot is in :persistent_term.
  use AshEnterprise.DataCase, async: false

  import AshEnterprise.Test.DailyFixtures

  alias AshAgent.Invocation.Target
  alias AshEnterprise.Acp.Commands
  alias AshEnterprise.Assistant.Requests
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Execution
  alias AshEnterprise.Platform.{Seeder, SystemActor}
  alias AshEnterprise.Promotion.{Candidate, Refused, Slot}
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Test.PromotionSlots

  require Ash.Query

  @acts [:promote, :rollback, :purge_now]
  @broad for right <- [:read, :create, :write, :delete, :assign, :share],
             do: {Slot, right, :global}

  setup do
    ctx = tenant!(builder?: true)
    member = member!(ctx, "Platform staff", [])
    Seeder.grant_platform_operator(member.user)

    Map.merge(PromotionSlots.switched!(), %{
      ctx: ctx,
      operator: %{member | actor: actor(member.user)}
    })
  end

  describe "the platform operator" do
    test "may promote, roll back and purge, with no other grant on the slot", ctx do
      for act <- @acts, do: assert(may?(ctx.slot, act, ctx.operator.actor, ctx.operator.tenant))

      assert {:ok, %{epoch: 2}} = act(ctx.slot, :rollback, ctx.operator)
      slot = PromotionSlots.reload(ctx.slot)
      assert slot.current_candidate_id == ctx.retired.id

      assert {:ok, _slot} = act(slot, :purge_now, ctx.operator)
      assert PromotionSlots.reload(slot).retired_candidate_id == nil
      assert status(ctx.current) == :released
    end

    test "is named in the audit log by each act", ctx do
      assert {:ok, _slot} = act(ctx.slot, :rollback, ctx.operator)
      assert {:ok, _slot} = act(PromotionSlots.reload(ctx.slot), :purge_now, ctx.operator)

      assert [:rollback, :purge_now] -- audited(ctx.slot, ctx.operator.user.id) == []
    end

    test "opens a slot, and no system actor does", ctx do
      opts = [actor: ctx.operator.actor, tenant: ctx.operator.tenant]
      assert {:ok, %{epoch: 0}} = open(opts)
      for actor <- SystemActor.all(), do: refute(Ash.can?({Slot, :open}, actor))

      for tenant <- [nil, tenant!().tenant],
          do: refute(Ash.can?({Slot, :open}, ctx.operator.actor, tenant: tenant))
    end

    test "is told that what the slot served before is still in use, and nothing is released",
         ctx do
      AshPromotion.Counters.enter(ctx.retired.id)
      on_exit(fn -> AshPromotion.Counters.leave(ctx.retired.id) end)

      assert {:error, error} = act(ctx.slot, :purge_now, ctx.operator)
      assert {:in_flight, 1} = Refused.reason(error)
      assert Exception.message(error) =~ "still in use. Try again in a few minutes."

      assert {:error, answer} = confirm_verb("purge #{ctx.slot.key}", ctx.operator)
      answer = Exception.message(answer)
      assert answer =~ "still in use. Try again in a few minutes."
      refute answer =~ "Done"
      assert_kept(ctx)
      assert audited(ctx.slot, ctx.operator.user.id) == []
    end

    test "is told there is nothing to purge", ctx do
      assert {:ok, _slot} = act(ctx.slot, :purge_now, ctx.operator)
      slot = PromotionSlots.reload(ctx.slot)

      for act <- [:rollback, :purge_now] do
        assert {:error, error} = act(slot, act, ctx.operator)
        assert Exception.message(error) =~ "keeps nothing from before its last switch"
      end
    end

    @tag :capture_log
    test "is told in words that a purge comes before the next promotion", ctx do
      input = %{candidate_id: ctx.current.id}

      assert {:error, error} =
               Ash.update(ctx.slot, input,
                 action: :promote,
                 actor: ctx.operator.actor,
                 tenant: ctx.operator.tenant
               )

      assert Exception.message(error) =~ "Purge that first, then promote."

      assert {:error, answer} =
               confirm_verb("promote #{ctx.slot.key} #{ctx.current.sequence}", ctx.operator)

      answer = Exception.message(answer)
      assert answer =~ "Purge that first, then promote."
      for raw <- ["old_unreleased", "invalid_request", ctx.retired.id], do: refute(answer =~ raw)
      assert_kept(ctx)
    end

    test "is told when the slot changed since they read it", ctx do
      words = "This slot has changed since you looked at it."
      assert {:ok, _slot} = act(ctx.slot, :rollback, ctx.operator)

      # The same record again: what it would go back to is served now.
      for act <- [:rollback, :purge_now] do
        assert {:error, error} = act(ctx.slot, act, ctx.operator)
        message = Exception.message(error)
        assert message =~ words
        for raw <- ["stale record", "to promote", "version_number"], do: refute(message =~ raw)
        assert {:unexpected_status, _what, _status} = Refused.reason(error)
      end

      # Switched twice, what it keeps is in the state this record knows; only the epoch moved.
      assert {:ok, _slot} = act(PromotionSlots.reload(ctx.slot), :rollback, ctx.operator)
      assert {:error, error} = act(ctx.slot, :rollback, ctx.operator)
      assert Exception.message(error) =~ words
      refute Exception.message(error) =~ "stale record"
      assert PromotionSlots.reload(ctx.slot).epoch == 3
    end

    @tag :capture_log
    test "is told each reason once, and only the ones to act on", ctx do
      purge_first =
        "This slot still keeps what it served before its last switch. Purge that first, then promote"

      other = PromotionSlots.switched!()

      for {candidate_id, reason} <- [
            {ctx.current.id, "This slot has no candidate in shadow to promote."},
            {other.current.id, "This candidate belongs to another slot."},
            {Ash.UUID.generate(), "No candidate of this slot was named to promote."}
          ] do
        assert {:ok, %{status: :rejected} = row} =
                 Execution.invoke(
                   Target.name(Slot, :promote),
                   %{"id" => ctx.slot.id, "candidate_id" => candidate_id},
                   %{key: "SYNTHETIC:#{candidate_id}"},
                   actor: ctx.operator.actor,
                   tenant: ctx.operator.tenant
                 )

        assert Enum.sort(Requests.rejection_messages(row)) ==
                 Enum.sort([reason, purge_first <> "."])
      end

      assert {:error, error} =
               confirm_verb("promote #{ctx.slot.key} #{ctx.current.sequence}", ctx.operator)

      answer = Exception.message(error)
      for once <- [purge_first, "Nothing was changed"], do: assert(times(answer, once) == 1)
    end

    test "reaches no other write", ctx do
      for act <- [:build_shadow, :purge, :demote_by_guard, :record_reading] do
        refute may?(ctx.slot, act, ctx.operator.actor, ctx.operator.tenant)
      end
    end

    test "is refused in no tenant and in another tenant", ctx do
      other = tenant!()

      for act <- @acts, tenant <- [nil, other.tenant] do
        refute may?(ctx.slot, act, ctx.operator.actor, tenant)
      end

      assert_kept(ctx)
    end

    test "is refused once their account is deactivated", ctx do
      gone = deactivate!(ctx.operator)
      for act <- @acts, do: refute(may?(ctx.slot, act, gone.actor, gone.tenant))
    end
  end

  describe "anyone else" do
    setup ctx do
      unplaced = %{ctx.ctx.user | owning_business_unit_id: nil}

      # The first is an administrator and a builder; the second holds every right on slots.
      %{
        others: [
          {"administrator and builder", ctx.ctx.actor, ctx.ctx.tenant},
          {"every right on slots", member!(ctx.ctx, "Broad", @broad).actor, ctx.ctx.tenant},
          {"administrator, no tenant named", ctx.ctx.actor, nil},
          {"another tenant's administrator", tenant!().actor, ctx.ctx.tenant},
          {"person in no tenant",
           ActorContext.attach(unplaced, %ActorContext{user_id: unplaced.id}), nil},
          {"nobody", nil, ctx.ctx.tenant}
        ]
      }
    end

    # A form logs each refusal it has no field for.
    @tag :capture_log
    test "is refused the action, a bulk update and a form", ctx do
      for {who, actor, tenant} <- ctx.others, act <- [:rollback, :purge_now] do
        opts = [actor: actor, tenant: tenant]

        assert {:error, %Ash.Error.Forbidden{}} =
                 Ash.update(ctx.slot, %{}, [action: act] ++ opts),
               "#{who}: #{act}"

        bulk =
          Slot
          |> Ash.Query.filter(id == ^ctx.slot.id)
          |> Ash.bulk_update(
            act,
            %{},
            [strategy: [:stream, :atomic], return_errors?: true] ++ opts
          )

        # Someone who may not read the slot either finds no row to act on.
        assert bulk.status == :error or bulk.records in [nil, []], "#{who}: bulk #{act}"

        assert {:error, _form} =
                 ctx.slot
                 |> AshPhoenix.Form.for_update(act, opts)
                 |> AshPhoenix.Form.submit(params: %{}),
               "#{who}: form #{act}"
      end

      for {who, actor, tenant} <- ctx.others do
        refute may?(ctx.slot, :promote, actor, tenant), who
        assert {:error, %Ash.Error.Forbidden{}} = open(actor: actor, tenant: tenant), who
      end

      assert_kept(ctx)
    end
  end

  describe "the chat verbs and a governed request" do
    test "run for the operator once they confirm", ctx do
      assert {:ok, %{spec: %{action: :confirm}}} =
               Commands.route("rollback #{ctx.slot.key}", ctx.operator.actor)

      assert_kept(ctx)
      assert {:ok, done} = confirm_verb("rollback #{ctx.slot.key}", ctx.operator)
      assert done =~ "Done: Slot.rollback"
      assert {:ok, done} = confirm_verb("purge #{ctx.slot.key}", ctx.operator)
      assert done =~ "Done: Slot.purge_now"
      assert PromotionSlots.reload(ctx.slot).retired_candidate_id == nil
    end

    test "change nothing for an administrator who confirms", ctx do
      for verb <- ["rollback", "purge"] do
        # A refusal of permission says its code, and nothing in words.
        assert {:error, error} = confirm_verb("#{verb} #{ctx.slot.key}", ctx.ctx)
        assert Exception.message(error) =~ ~r/Slot\.\w+ rejected: not_permitted\. Nothing/
      end

      # What the slot refuses for its own reasons is answered with those.
      assert {:error, error} = confirm_verb("promote #{ctx.slot.key} 1", ctx.ctx)
      assert Exception.message(error) =~ "Purge that first, then promote"

      assert_kept(ctx)
    end

    test "a request by anyone else is rejected before anyone is asked to approve it", ctx do
      for act <- [:rollback, :purge_now] do
        assert {:ok, %{status: :rejected, error_code: "not_permitted"}} =
                 request(act, ctx, ctx.ctx)

        assert {:ok, %{status: :awaiting_approval}} = request(act, ctx, ctx.operator)
      end

      assert_kept(ctx)
    end
  end

  defp times(text, words), do: length(String.split(text, words)) - 1

  defp may?(slot, :promote, actor, tenant),
    do:
      slot
      |> Ash.Changeset.for_update(:promote, %{candidate_id: Ash.UUID.generate()},
        actor: actor,
        tenant: tenant
      )
      |> then(&Ash.can?(%{&1 | valid?: true, errors: []}, actor, tenant: tenant))

  defp may?(slot, act, actor, tenant), do: Ash.can?({slot, act}, actor, tenant: tenant)

  defp open(opts) do
    key = "opened.slot.#{System.unique_integer([:positive])}"

    Ash.create(
      Slot,
      %{key: key, contract: %{"input" => %{}, "output" => "string"}},
      [action: :open] ++ opts
    )
  end

  defp act(slot, act, person),
    do: Ash.update(slot, %{}, action: act, actor: person.actor, tenant: person.tenant)

  defp confirm_verb(text, person) do
    assert {:ok, %{spec: %{action: :confirm, inputs: inputs}}} =
             Commands.route(text, person.actor)

    Execution.confirm_invocation(inputs.target, inputs.args, inputs.key,
      actor: person.actor,
      tenant: person.tenant
    )
  end

  defp request(act, ctx, person) do
    Execution.invoke(
      Target.name(Slot, act),
      %{"id" => ctx.slot.id},
      %{key: "SYNTHETIC:#{act}:#{person.user.id}"},
      actor: person.actor,
      tenant: person.tenant
    )
  end

  defp assert_kept(%{slot: slot} = ctx) do
    kept = PromotionSlots.reload(slot)

    assert {kept.epoch, kept.current_candidate_id, kept.retired_candidate_id} ==
             {slot.epoch, ctx.current.id, ctx.retired.id}

    assert {status(ctx.current), status(ctx.retired)} == {:active, :retired}
  end

  defp audited(slot, user_id) do
    EventLog
    |> Ash.Query.filter(record_id == ^slot.id and user_id == ^user_id)
    |> Ash.read!(authorize?: false)
    |> Enum.map(& &1.action)
  end

  defp status(candidate), do: Ash.get!(Candidate, candidate.id, authorize?: false).status
end
