defmodule AshEnterpriseWeb.A2ui.StewardWhyTest do
  @moduledoc """
  The steward's Why (ADR 0078): the golden-record detail links the name and the
  email, and the steward queue's detail links the score, to the Why page opened
  on that value's answer. Offered only behind `ont_steward_why`, and only while
  `ont_why` opens the page; a flag offers a link and authorizes nothing.

  What must not happen comes first: a link with either flag off, a link that
  opens an answer for a record the person may not read.

  SYNTHETIC data only.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  import AshEnterprise.Mdm.TestSupport, only: [staged_candidate!: 4]
  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, tenant!: 1, member!: 3, actor: 1]
  import Phoenix.LiveViewTest

  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Canonical.Person
  alias AshEnterprise.Flags
  alias AshEnterprise.Mdm.{ImportBatch, MatchCandidate, MatchRuleSet, StagedRecord}
  alias AshEnterprise.Provenance
  alias AshEnterpriseWeb.A2ui.{MdmGoldenUI, MdmStewardUI}

  setup do
    admin = tenant!()

    steward =
      member!(admin, "Steward", [
        {MatchCandidate, :read, :global},
        {StagedRecord, :read, :global},
        {ImportBatch, :read, :global},
        {Person, :read, :basic}
      ])

    # A golden the steward owns (Person is owner-only), and a candidate pairing
    # a staged row with it.
    {_theirs, staged, _golden} =
      staged_candidate!(admin.tenant, admin.user, "Ann Dup", "ann.dup@example.test")

    golden =
      Person
      |> Ash.Changeset.for_create(:upsert_from_source, %{
        name: "Ann Golden",
        email: "ann.golden-#{System.unique_integer([:positive])}@example.test",
        owner_id: steward.user.id,
        owning_business_unit_id: steward.user.owning_business_unit_id
      })
      |> Ash.create!(tenant: admin.tenant, authorize?: false)

    candidate =
      MatchCandidate
      |> Ash.Changeset.for_create(:create, %{
        staged_record_id: staged.id,
        golden_resource: "AshEnterprise.Canonical.Person",
        golden_id: golden.id,
        score: Decimal.new("0.72"),
        explanation: %{"email_exact" => %{"c" => "1", "w" => "1.0"}}
      })
      |> Ash.create!(tenant: admin.tenant, authorize?: false)

    %{admin: admin, steward: steward, candidate: candidate, golden: golden}
  end

  # The projector's write path: the upsert states what the source said.
  defp project!(owner, email, name, source, observed_at) do
    Person
    |> Ash.Changeset.for_create(
      :upsert_from_source,
      %{
        email: email,
        name: name,
        statement_source: source,
        statement_observed_at: observed_at,
        owner_id: owner.user.id,
        owning_business_unit_id: owner.user.owning_business_unit_id
      },
      tenant: owner.tenant,
      authorize?: false
    )
    |> Ash.create!(upsert?: true, upsert_identity: :unique_email_bidx, upsert_fields: [])
  end

  defp turn_on!(admin, key),
    do: Flags.set_flag!(key, %{state: :on}, actor: admin.actor, tenant: admin.tenant)

  # The flags are resolved into the person's context once per request: a fresh
  # context sees the rows the test just wrote.
  defp fresh(person), do: %{person | actor: actor(person.user)}

  defp detail(ui, context, id, person) do
    person = fresh(person)

    state =
      AshA2ui.Info.context_state_for(ui, %{to_string(context) => id},
        actor: person.actor,
        tenant: person.tenant
      )

    %{"updateDataModel" => %{"value" => value}} =
      AshA2ui.Info.build_data_model(ui,
        actor: person.actor,
        tenant: person.tenant,
        context_state: state
      )

    get_in(value, ["detail", to_string(context)])
  end

  defp golden_detail(person, golden), do: detail(MdmGoldenUI, :person, golden.id, person)

  defp candidate_detail(person, candidate),
    do: detail(MdmStewardUI, :candidate, candidate.id, person)

  defp href(detail, field), do: get_in(detail, ["_links", field, "href"])

  defp address(href) do
    %URI{path: "/app/why", query: query} = URI.parse(href)
    get_in(Plug.Conn.Query.decode(query), ["report", "why", "address"])
  end

  # The detail card's rows, by element id: each Why row is declared, and drawn
  # only while it holds a value.
  defp component(ui, id, person) do
    ui
    |> AshA2ui.Info.build_surface(actor: person.actor, tenant: person.tenant)
    |> find_id(id)
  end

  defp find_id(%{"id" => id} = element, id), do: element
  defp find_id(map, id) when is_map(map), do: map |> Map.values() |> find_id(id)
  defp find_id(list, id) when is_list(list), do: Enum.find_value(list, &find_id(&1, id))
  defp find_id(_leaf, _id), do: nil

  defp sign_in(user) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)

    build_conn()
    |> Plug.Test.init_test_session(%{})
    |> Plug.Conn.put_session("user_token", token)
  end

  # Opens a link and returns the rows the page answered with, if any.
  defp follow(user, href) do
    {:ok, view, _html} = live(sign_in(user), href)
    assert_push_event(view, "a2ui:messages", %{messages: _bootstrap}, 5_000)
    assert_push_event(view, "a2ui:messages", %{messages: messages}, 5_000)

    Enum.find_value(messages, [], fn
      %{"updateDataModel" => %{"path" => "/report/why/rows", "value" => rows}} -> rows
      _other -> nil
    end)
  end

  describe "with a flag off there is no link" do
    test "both off", %{steward: steward, golden: golden, candidate: candidate} do
      golden = golden_detail(steward, golden)
      assert golden["name_why"] == nil
      assert golden["email_why"] == nil
      assert href(golden, "name_why") == nil
      assert href(golden, "email_why") == nil

      candidate = candidate_detail(steward, candidate)
      assert candidate["score_why"] == nil
      assert href(candidate, "score_why") == nil
    end

    test "the steward's flag without the Why page", %{
      admin: admin,
      steward: steward,
      golden: golden,
      candidate: candidate
    } do
      turn_on!(admin, "ont_steward_why")

      assert href(golden_detail(steward, golden), "name_why") == nil
      assert href(candidate_detail(steward, candidate), "score_why") == nil
    end

    test "the Why page without the steward's flag", %{
      admin: admin,
      steward: steward,
      golden: golden,
      candidate: candidate
    } do
      turn_on!(admin, "ont_why")

      assert href(golden_detail(steward, golden), "name_why") == nil
      assert href(candidate_detail(steward, candidate), "score_why") == nil
    end
  end

  test "the Why rows are declared on both details, and drawn only with a value", %{
    steward: steward
  } do
    for {ui, id} <- [
          {MdmGoldenUI, "detail_person_detail_field_name_why"},
          {MdmGoldenUI, "detail_person_detail_field_email_why"},
          {MdmStewardUI, "detail_candidate_detail_field_score_why"}
        ] do
      assert %{"hideWhenEmpty" => true} = component(ui, id, steward), id
    end
  end

  describe "with both flags on" do
    setup %{admin: admin} do
      turn_on!(admin, "ont_why")
      turn_on!(admin, "ont_steward_why")
      :ok
    end

    test "the golden's name and email link to their answers", %{
      steward: steward,
      golden: golden
    } do
      detail = golden_detail(steward, golden)

      assert detail["name_why"] == "Where it came from"
      assert address(href(detail, "name_why")) == "#{Provenance.base()}/person/#{golden.id}#name"

      assert address(href(detail, "email_why")) ==
               "#{Provenance.base()}/person/#{golden.id}#email"
    end

    test "the candidate's score links to why the pair matched", %{
      steward: steward,
      candidate: candidate
    } do
      detail = candidate_detail(steward, candidate)

      assert detail["score_why"] == "Why it scored this"

      assert address(href(detail, "score_why")) ==
               "#{Provenance.base()}/match_candidate/#{candidate.id}#score"
    end

    test "the link opens the page already answered, as the steward", %{
      steward: steward,
      golden: golden,
      candidate: candidate
    } do
      rows = follow(steward.user, href(golden_detail(steward, golden), "name_why"))
      assert rows != []

      rows = follow(steward.user, href(candidate_detail(steward, candidate), "score_why"))
      assert rows != []
      assert Enum.any?(rows, &(&1["what"] == "set by"))
    end

    test "competing statements are listed by source and date, never by value" do
      operator = tenant!(operator?: true)
      turn_on!(operator, "ont_why")
      turn_on!(operator, "ont_steward_why")

      steward =
        member!(operator, "Golden steward", [
          {Person, :read, :basic},
          {MatchRuleSet, :read, :global},
          {EventLog, :read, :global}
        ])

      address = "competing-#{System.unique_integer([:positive])}@example.test"
      golden = project!(steward, address, "First Statement", "gmail", ~U[2026-01-01 00:00:00Z])
      project!(steward, address, "Second Statement", "slack", ~U[2026-02-01 00:00:00Z])

      rows = follow(steward.user, href(golden_detail(steward, golden), "name_why"))

      competed = Enum.filter(rows, &String.starts_with?(&1["summary"] || "", "competed:"))

      assert [%{"what" => "used", "at" => at, "value" => nil} = row] = competed
      assert at != nil
      assert row["summary"] =~ ~r/gmail|slack/
      # One statement stands and is the value; the other is named only by its
      # source and date.
      refute inspect(rows) =~ "First Statement" and inspect(rows) =~ "Second Statement"
    end

    test "a link followed by a person who may not read the record answers nothing", %{
      admin: admin,
      steward: steward,
      golden: golden
    } do
      link = href(golden_detail(steward, golden), "name_why")
      outsider = member!(admin, "Outsider", [{MatchCandidate, :read, :global}])

      assert follow(outsider.user, link) == []
    end
  end
end
