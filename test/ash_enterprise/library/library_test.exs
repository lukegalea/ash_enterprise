defmodule AshEnterprise.LibraryTest do
  @moduledoc """
  The Library (ADR 0100) on this application's own records, tenancy and grants: what may be
  nominated, who may review it, what an offer names, and what it does not grant. The rules
  themselves are `AshPlatform.Library`'s and are tested there too; here they run through this
  application's lookup and its grant union. SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: true

  import Ash.Signals.Test
  import Ecto.Query, only: [from: 2]

  require Ash.Query

  alias AshEnterprise.Artifacts
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Decisions.Definition
  alias AshEnterprise.Library
  alias AshEnterprise.Library.{Nomination, Offer, Versions}
  alias AshEnterprise.Platform.{AutomationPrincipal, SystemActor}
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Test.DailyFixtures
  alias AshPlatform.{Attribution, Library.Signals}

  @reads [{Definition, :read, :global}, {Nomination, :read, :global}, {Offer, :read, :global}]
  @writes [
    {Nomination, :create, :global},
    {Nomination, :write, :global},
    {Offer, :create, :global},
    {Offer, :write, :global}
  ]

  setup do
    admin = DailyFixtures.tenant!()

    %{
      admin: admin,
      ann: DailyFixtures.member!(admin, "Library Ann", @reads ++ @writes),
      ben: DailyFixtures.member!(admin, "Library Ben", @reads ++ @writes),
      decision: published!(admin.tenant)
    }
  end

  defp dmn(output) do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <definitions xmlns="https://www.omg.org/spec/DMN/20230324/MODEL/" id="triage_definitions"
                 name="Triage" namespace="https://example.test/dmn/triage"
                 expressionLanguage="https://www.omg.org/spec/DMN/20230324/FEEL/"
                 typeLanguage="https://www.omg.org/spec/DMN/20230324/FEEL/">
      <inputData id="input_age" name="age"><variable id="var_age" name="age" typeRef="string"/></inputData>
      <decision id="decision_band" name="Band">
        <variable id="var_band" name="Band" typeRef="string"/>
        <informationRequirement id="req_age"><requiredInput href="#input_age"/></informationRequirement>
        <decisionTable id="table_band" hitPolicy="UNIQUE">
          <input id="clause_age"><inputExpression id="expr_age" typeRef="string"><text>age</text></inputExpression></input>
          <output id="out_band" name="band" typeRef="string"/>
          <rule id="rule_any"><inputEntry id="ie_any"><text>-</text></inputEntry><outputEntry id="oe_any"><text>"#{output}"</text></outputEntry></rule>
        </decisionTable>
      </decision>
    </definitions>
    """
  end

  defp draft!(tenant, key \\ "library.triage", output \\ "review") do
    Definition.create!(%{key: key, name: key, xml: dmn(output)},
      actor: SystemActor.process(),
      tenant: tenant
    )
  end

  defp published!(tenant, key \\ "library.triage", output \\ "review") do
    tenant
    |> draft!(key, output)
    |> Definition.publish!(actor: SystemActor.process(), tenant: tenant)
  end

  defp as(person), do: [actor: person.actor, tenant: person.tenant]

  defp input(decision, overrides \\ %{}) do
    Map.merge(
      %{
        type: "decision",
        key: decision.key,
        version: to_string(decision.version),
        content_hash: decision.content_hash,
        purpose: "SYNTHETIC: sorting referrals",
        positive_case: "SYNTHETIC: test/triage_test.exs",
        negative_case: "SYNTHETIC: never for emergencies"
      },
      overrides
    )
  end

  defp nominate(person, decision, overrides \\ %{}),
    do: Library.nominate(input(decision, overrides), as(person))

  defp nominated!(person, decision) do
    {:ok, nomination} = nominate(person, decision)
    nomination
  end

  defp review(person, nomination, outcome \\ :accepted, note \\ "SYNTHETIC: checked"),
    do: Library.review_nomination(nomination, outcome, %{review_note: note}, as(person))

  defp accepted!(ctx) do
    {:ok, nomination} = review(ctx.ben, nominated!(ctx.ann, ctx.decision))
    nomination
  end

  defp offered!(ctx) do
    {:ok, offer} = Library.offer(accepted!(ctx).id, as(ctx.ann))
    offer
  end

  # An agent acting for `person`, with everything `person` may do.
  defp agent_for(person) do
    context = ActorContext.build(person.user, tenant: person.tenant)

    actor =
      AutomationPrincipal.acting(
        AutomationPrincipal.recipe_runner(),
        person.user.id,
        "library",
        ActorContext.intersect(context, %{context | automation: :recipe_runner})
      )

    %{person | actor: actor}
  end

  # The stored content changes under the same version, as only a repair past the actions could.
  defp rewrite!(decision, changes) do
    {1, _} =
      AshEnterprise.Repo.update_all(
        from(d in "dmn_definitions", where: d.id == type(^decision.id, Ecto.UUID)),
        set: changes
      )
  end

  defp refusal({:error, error}),
    do: error |> Ash.Error.to_error_class() |> Exception.message()

  defp stored(resource), do: Ash.read!(resource, authorize?: false)

  describe "the path from a nomination to a withdrawal" do
    test "one person nominates, another accepts, and the first may offer it", ctx do
      nomination = nominated!(ctx.ann, ctx.decision)

      assert nomination.state == :nominated
      assert nomination.nominated_by_id == ctx.ann.user.id
      assert nomination.organization_id == ctx.admin.tenant
      # What the caller of a decision supplies is not something the decision uses.
      assert Artifacts.header(Artifacts.fetch(:decision), ctx.decision, ctx.ann.actor).references ==
               [{:input, "age"}]

      assert nomination.dependencies == []

      assert {:ok, %{state: :accepted} = accepted} = review(ctx.ben, nomination)
      assert accepted.reviewed_by_id == ctx.ben.user.id

      assert {:ok, offer} = Library.offer(accepted.id, as(ctx.ann))

      assert {offer.type, offer.key, offer.version, offer.content_hash} ==
               {"decision", ctx.decision.key, "1", ctx.decision.content_hash}

      assert [%{id: id}] = Library.list_available_offers!(as(ctx.ben))
      assert id == offer.id

      assert {:ok, withdrawn} =
               Library.withdraw_offer(offer, "SYNTHETIC: superseded", as(ctx.ben))

      assert withdrawn.state == :withdrawn
      assert Library.list_available_offers!(as(ctx.ben)) == []

      # Its own page still says why, and the version itself is untouched.
      assert Library.get_offer!(offer.id, as(ctx.ann)).withdrawal_reason ==
               "SYNTHETIC: superseded"

      assert Ash.get!(Definition, ctx.decision.id, as(ctx.ann)).status == :published
    end

    test "each act is on the audit trail as the person who took it", ctx do
      offer = offered!(ctx)

      events =
        EventLog
        |> Ash.Query.filter(record_id in ^[offer.id, offer.nomination_id])
        |> Ash.read!(authorize?: false, tenant: ctx.admin.tenant)

      assert events |> Enum.map(&{&1.action, &1.user_id}) |> Enum.sort() ==
               Enum.sort(
                 nominate: ctx.ann.user.id,
                 review: ctx.ben.user.id,
                 offer: ctx.ann.user.id
               )
    end

    test "each act tells the application, with ids and the reference only", ctx do
      %{key: key, content_hash: hash} = ctx.decision

      %{id: nomination_id} =
        nomination =
        assert_emits_signal(
          Signals,
          :nominated,
          %{type: "decision", key: ^key, version: "1", content_hash: ^hash},
          fn -> nominated!(ctx.ann, ctx.decision) end
        )

      {:ok, _accepted} =
        assert_emits_signal(
          Signals,
          :reviewed,
          %{nomination_id: ^nomination_id, outcome: :accepted},
          fn -> review(ctx.ben, nomination) end
        )

      {:ok, %{id: offer_id} = offer} =
        assert_emits_signal(Signals, :offered, %{nomination_id: ^nomination_id}, fn ->
          Library.offer(nomination_id, as(ctx.ann))
        end)

      assert_emits_signal(Signals, :withdrawn, %{offer_id: ^offer_id}, fn ->
        Library.withdraw_offer(offer, "SYNTHETIC: done", as(ctx.ann))
      end)
    end

    test "a refused act tells nobody and writes nothing", ctx do
      refute_emits_signal(Signals, :nominated, %{}, fn ->
        nominate(ctx.ann, ctx.decision, %{content_hash: "other"})
      end)

      assert stored(Nomination) == []
    end

    test "a declined nomination is not offered, and is not reviewed again", ctx do
      {:ok, declined} = review(ctx.ben, nominated!(ctx.ann, ctx.decision), :declined)

      assert refusal(Library.offer(declined.id, as(ctx.ann))) =~ "has not been accepted"
      assert {:error, _final} = review(ctx.ben, declined, :accepted)
    end

    test "a nomination is offered once", ctx do
      offer = offered!(ctx)
      assert {:error, _taken} = Library.offer(offer.nomination_id, as(ctx.ben))
      assert length(stored(Offer)) == 1
    end
  end

  describe "a second person reviews" do
    test "not the one who nominated", ctx do
      nomination = nominated!(ctx.ann, ctx.decision)
      assert refusal(review(ctx.ann, nomination)) =~ "someone who did not make it"
      assert [%{state: :nominated}] = stored(Nomination)
    end

    test "not the person an agent nominated for", ctx do
      nomination = nominated!(agent_for(ctx.ann), ctx.decision)
      assert nomination.nominated_by_id == ctx.ann.user.id

      assert refusal(review(ctx.ann, nomination)) =~ "someone who did not make it"
      assert {:ok, %{state: :accepted}} = review(ctx.ben, nomination)
    end

    test "not an agent, whoever it acts for", ctx do
      nomination = nominated!(ctx.ann, ctx.decision)

      for person <- [ctx.ann, ctx.ben],
          do: assert({:error, _refused} = review(agent_for(person), nomination))

      assert [%{state: :nominated}] = stored(Nomination)
    end

    test "not an operator reviewing for someone else what they nominated", ctx do
      nomination = nominated!(ctx.ann, ctx.decision)
      for_ben = %{ctx.ben | actor: Attribution.acting_as(ctx.ben.actor, ctx.ann.user)}

      assert refusal(review(for_ben, nomination)) =~ "someone who did not make it"
    end

    test "and writes a note", ctx do
      nomination = nominated!(ctx.ann, ctx.decision)
      assert {:error, _required} = review(ctx.ben, nomination, :accepted, nil)
      assert {:error, _blank} = review(ctx.ben, nomination, :accepted, "  ")
    end

    test "an agent and a system actor neither offer nor withdraw", ctx do
      nomination = accepted!(ctx)

      for actor <- [agent_for(ctx.ben).actor, SystemActor.process(), SystemActor.oban()] do
        assert {:error, _refused} =
                 Library.offer(nomination.id, actor: actor, tenant: ctx.admin.tenant)
      end

      {:ok, offer} = Library.offer(nomination.id, as(ctx.ann))

      for actor <- [agent_for(ctx.ben).actor, SystemActor.process(), SystemActor.oban()] do
        assert {:error, _refused} =
                 Library.withdraw_offer(offer, "SYNTHETIC",
                   actor: actor,
                   tenant: ctx.admin.tenant
                 )
      end

      assert [%{state: :offered}] = stored(Offer)
    end
  end

  describe "who may act" do
    test "each act needs its own grant", ctx do
      reader = DailyFixtures.member!(ctx.admin, "Library reader", @reads)
      nomination = nominated!(ctx.ann, ctx.decision)

      assert {:error, %Ash.Error.Forbidden{}} = nominate(reader, ctx.decision)
      assert {:error, %Ash.Error.Forbidden{}} = review(reader, nomination)

      {:ok, _accepted} = review(ctx.ben, nomination)
      assert {:error, %Ash.Error.Forbidden{}} = Library.offer(nomination.id, as(reader))

      {:ok, offer} = Library.offer(nomination.id, as(ctx.ann))

      assert {:error, %Ash.Error.Forbidden{}} =
               Library.withdraw_offer(offer, "SYNTHETIC", as(reader))
    end

    test "someone who cannot read the version can neither nominate nor review nor offer it",
         ctx do
      blind =
        DailyFixtures.member!(
          ctx.admin,
          "Library blind",
          List.delete(@reads, {Definition, :read, :global}) ++ @writes
        )

      assert refusal(nominate(blind, ctx.decision)) =~ "was not found"

      nomination = nominated!(ctx.ann, ctx.decision)
      assert refusal(review(blind, nomination)) =~ "was not found"

      {:ok, _accepted} = review(ctx.ben, nomination)
      assert refusal(Library.offer(nomination.id, as(blind))) =~ "was not found"
    end

    test "reading an offer gives no right to the version it names", ctx do
      offer = offered!(ctx)
      shopper = DailyFixtures.member!(ctx.admin, "Shopper", [{Offer, :read, :global}])

      assert [%{id: id}] = Library.list_available_offers!(as(shopper))
      assert id == offer.id

      assert Ash.read!(Definition, as(shopper)) == []
      assert {:error, _unreadable} = Ash.get(Definition, ctx.decision.id, as(shopper))
      assert {:ok, []} = Artifacts.list(Artifacts.fetch(:decision), shopper.actor)
    end

    test "another tenant's person reaches nothing", ctx do
      offer = offered!(ctx)
      nomination = nominated!(ctx.ann, ctx.decision)
      other = DailyFixtures.tenant!()
      into = %{actor: other.actor, tenant: ctx.admin.tenant}

      for person <- [other, into] do
        assert Library.list_nominations!(as(person)) == []
        assert Library.list_available_offers!(as(person)) == []
        assert {:error, _} = Library.get_offer(offer.id, as(person))
        assert {:error, _} = nominate(person, ctx.decision)
        assert {:error, _} = Library.get_nomination(nomination.id, as(person))
        assert {:error, _} = Library.offer(nomination.id, as(person))
        assert {:error, _} = Library.withdraw_offer(offer, "SYNTHETIC", as(person))
      end

      # Even handed the row: in this tenant they hold nothing, in their own it is not there.
      assert {:error, _} = review(into, nomination)
      assert_raise Ash.Error.Invalid, ~r/not found/, fn -> review(other, nomination) end

      assert Enum.sort(Enum.map(stored(Nomination), & &1.state)) == [:accepted, :nominated]
      assert [%{state: :offered}] = stored(Offer)
    end

    test "an act that names no tenant is refused", ctx do
      assert {:error, _} = Library.nominate(input(ctx.decision), actor: ctx.ann.actor)
      assert stored(Nomination) == []
    end
  end

  describe "the exact version" do
    test "content other than what is stored is refused, and said to be so", ctx do
      assert refusal(nominate(ctx.ann, ctx.decision, %{content_hash: "other"})) =~
               "is not the content that was named"
    end

    test "a version changed since it was nominated is neither accepted nor offered", ctx do
      nomination = nominated!(ctx.ann, ctx.decision)
      rewrite!(ctx.decision, content_hash: "changed")
      assert refusal(review(ctx.ben, nomination)) =~ "is not the content that was named"

      rewrite!(ctx.decision, content_hash: ctx.decision.content_hash)
      {:ok, _accepted} = review(ctx.ben, nomination)

      rewrite!(ctx.decision, content_hash: "changed")

      assert refusal(Library.offer(nomination.id, as(ctx.ann))) =~
               "is not the content that was named"
    end

    test "a later version does not change what was nominated", ctx do
      nomination = nominated!(ctx.ann, ctx.decision)
      second = published!(ctx.admin.tenant, ctx.decision.key, "urgent")
      assert second.version == 2

      assert {:ok, %{version: "1"}} = review(ctx.ben, nomination)
    end

    test "a missing version, a draft and a retired one are refused", ctx do
      draft = draft!(ctx.admin.tenant, "library.draft")

      retired =
        ctx.admin.tenant
        |> published!("library.retired")
        |> Definition.retire!(actor: SystemActor.process(), tenant: ctx.admin.tenant)

      assert refusal(nominate(ctx.ann, ctx.decision, %{version: "9"})) =~ "was not found"
      assert refusal(nominate(ctx.ann, ctx.decision, %{key: "nobody"})) =~ "was not found"
      assert refusal(nominate(ctx.ann, draft)) =~ "was not found"
      assert refusal(nominate(ctx.ann, retired)) =~ "was not found"
    end

    test "a reference that leaves a part out is refused", ctx do
      for part <- [:type, :key, :version, :content_hash], missing <- [nil, "", "  "] do
        assert {:error, _} = nominate(ctx.ann, ctx.decision, %{part => missing})
      end
    end

    test "a nomination without its evidence is refused", ctx do
      for part <- [:purpose, :positive_case, :negative_case], missing <- [nil, "", "  "] do
        assert {:error, _} = nominate(ctx.ann, ctx.decision, %{part => missing})
      end

      assert stored(Nomination) == []
    end

    test "a decision whose compiled form is not there cannot say what it uses", ctx do
      rewrite!(ctx.decision, graph: nil)

      assert refusal(nominate(ctx.ann, ctx.decision)) =~ "does not say what it depends on"
    end
  end

  describe "which types" do
    test "every other type the registry keeps is refused by name, with its reason", ctx do
      others = for %{type: type} <- Artifacts.all(), type != :decision, do: to_string(type)
      assert "agent" in others and "surface" in others

      for type <- others do
        assert refusal(nominate(ctx.ann, ctx.decision, %{type: type})) =~ Versions.refusal(type)
        assert {:error, :not_offered} = Versions.resolve(ref(ctx.decision, type), as(ctx.ann))
      end

      assert Versions.refusal("agent") =~ "no version to pin"
      assert Versions.refusal("surface") =~ "it has no version"
      assert Versions.refusal("decision") == nil
    end

    test "a type nobody keeps is refused as that", ctx do
      assert refusal(nominate(ctx.ann, ctx.decision, %{type: "spreadsheet"})) =~
               "spreadsheet is not a type of version kept here"
    end
  end

  describe "the lookup" do
    test "finds the exact version as the person asking", ctx do
      assert {:ok, %{content_hash: hash, dependencies: []}} =
               Versions.resolve(ref(ctx.decision), as(ctx.ann))

      assert hash == ctx.decision.content_hash
    end

    test "never answers for a tenant that is not the actor's own", ctx do
      other = DailyFixtures.tenant!()

      assert {:error, :other_tenant} =
               Versions.resolve(ref(ctx.decision), actor: ctx.ann.actor, tenant: other.tenant)

      assert {:error, :other_tenant} =
               Versions.resolve(ref(ctx.decision), actor: ctx.ann.actor, tenant: nil)

      assert {:error, :other_tenant} =
               Versions.resolve(ref(ctx.decision), actor: nil, tenant: nil)
    end

    test "a hash that differs is answered with the stored one, never as a match", ctx do
      assert {:ok, %{content_hash: hash, dependencies: nil}} =
               Versions.resolve(%{ref(ctx.decision) | content_hash: "other"}, as(ctx.ann))

      assert hash == ctx.decision.content_hash
    end

    test "a read that fails is never a version", ctx do
      # A tenant that is no id makes the read itself fail.
      context = ActorContext.for_actor(ctx.ann.actor)
      broken = ActorContext.attach(ctx.ann.actor, %{context | organization_id: "not-an-id"})

      assert {:error, _reason} =
               Versions.resolve(ref(ctx.decision), actor: broken, tenant: "not-an-id")
    end
  end

  describe "dependencies on offer" do
    # No decision has one, so the row is written as one would be stored.
    test "says which are offered themselves, and does not require it", ctx do
      offer = offered!(ctx)
      parts = [:type, :key, :version, :content_hash]
      offered = Map.new(parts, &{Atom.to_string(&1), Map.fetch!(offer, &1)})
      changed = Map.put(offered, "content_hash", "other")

      {1, _} =
        AshEnterprise.Repo.update_all(
          from(o in "library_offers", where: o.id == type(^offer.id, Ecto.UUID)),
          set: [dependencies: [offered, changed]]
        )

      said = fn -> Ash.load!(offer, :offered_dependencies, as(ctx.ben)).offered_dependencies end
      assert said.() == [offered]

      {:ok, _withdrawn} = Library.withdraw_offer(offer, "SYNTHETIC: done", as(ctx.ann))
      assert said.() == []
    end
  end

  defp ref(decision, type \\ "decision") do
    {:ok, ref} = decision |> input(%{type: type}) |> AshPlatform.Library.Ref.new()
    ref
  end
end
