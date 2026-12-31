defmodule AshEnterpriseWeb.LibraryLiveTest do
  @moduledoc """
  The Library's pages (ADR 0100), clicked as real people with real grants: putting a version
  forward at `/app/library/nominate`, reviewing and offering it at `/app/library/nominations`,
  and finding and withdrawing it at `/app/library`. SYNTHETIC data only.
  """

  use AshEnterpriseWeb.ConnCase, async: true

  import AshEnterprise.Test.LibraryFixtures
  import Phoenix.LiveViewTest

  alias AshEnterprise.Decisions.Definition
  alias AshEnterprise.Library
  alias AshEnterprise.Library.{Nomination, Offer}
  alias AshEnterprise.Test.DailyFixtures

  @library "/app/library"
  @nominations "/app/library/nominations"
  @nominate "/app/library/nominate"

  @shelf [{Nomination, :read, :global}, {Offer, :read, :global}]
  @all @shelf ++
         [
           {Definition, :read, :global},
           {Nomination, :create, :global},
           {Nomination, :write, :global},
           {Offer, :create, :global},
           {Offer, :write, :global}
         ]

  setup do
    admin = DailyFixtures.tenant!()

    %{
      admin: admin,
      ann: DailyFixtures.member!(admin, "Library Ann", @all),
      ben: DailyFixtures.member!(admin, "Library Ben", @all),
      # Sees what is on offer and holds nothing on decisions.
      cat: DailyFixtures.member!(admin, "Library Cat", @shelf),
      decision: published!(admin.tenant)
    }
  end

  defp open(person, path, headers \\ []) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(person.user)

    conn =
      build_conn()
      |> Plug.Test.init_test_session(%{})
      |> Plug.Conn.put_session("user_token", token)

    conn = Enum.reduce(headers, conn, fn {k, v}, conn -> put_req_header(conn, k, v) end)
    {:ok, view, _html} = live(conn, path)
    view
  end

  defp surface(view, id) do
    assert_push_event(view, "a2ui:messages", %{messages: messages}, 10_000)

    Enum.find_value(messages, fn
      %{"createSurface" => %{"surfaceId" => ^id} = surface} -> surface
      _other -> nil
    end) || surface(view, id)
  end

  defp page(person, path, id), do: person |> open(path) |> surface(id) |> Map.fetch!("dataModel")

  defp call(view, id, name, context) do
    call = AshEnterprise.A2uiMessage.ash_action(id, name, context, source: id)
    render_hook(view, "a2ui:message", call)
    answered(view, call["callAgentFunction"]["functionCallId"], [])
  end

  # Every message up to the answer, which is where a refusal is said.
  defp answered(view, call_id, seen) do
    assert_push_event(view, "a2ui:messages", %{messages: messages}, 10_000)
    seen = seen ++ messages

    if Enum.any?(
         messages,
         &match?(%{"agentFunctionResponse" => %{"functionCallId" => ^call_id}}, &1)
       ),
       do: inspect(seen, limit: :infinity, printable_limit: :infinity),
       else: answered(view, call_id, seen)
  end

  defp click(person, path, id, action, record_id, values \\ %{}, component \\ "table") do
    view = open(person, path)
    _bootstrap = surface(view, id)

    call(view, id, "invoke", %{
      "action" => action,
      "recordId" => record_id,
      "component" => component,
      "values" => values
    })
  end

  defp nominated!(ctx) do
    {:ok, nomination} =
      Library.nominate(
        %{
          type: "decision",
          key: ctx.decision.key,
          version: to_string(ctx.decision.version),
          content_hash: ctx.decision.content_hash,
          purpose: "SYNTHETIC: sorting referrals",
          positive_case: "SYNTHETIC: test/triage_test.exs",
          negative_case: "SYNTHETIC: never for emergencies"
        },
        as(ctx.ann)
      )

    nomination
  end

  defp accepted!(ctx) do
    {:ok, nomination} =
      Library.review_nomination(
        nominated!(ctx),
        :accepted,
        %{review_note: "SYNTHETIC: checked"},
        as(ctx.ben)
      )

    nomination
  end

  defp offered!(ctx) do
    {:ok, offer} = Library.offer(accepted!(ctx).id, as(ctx.ann))
    offer
  end

  describe "putting a version forward" do
    test "lists published versions, and says why the other types cannot be offered", ctx do
      _draft = draft!(ctx.admin.tenant, "library.draft")
      records = page(ctx.ann, @nominate, "library_nominate")["records"]

      assert [%{"key" => "library.triage", "version" => "1"} = row] = records["versions"]
      assert row["content_hash"] == ctx.decision.content_hash
      assert row["_actions"] == ["nominate"]

      # Nothing the registry keeps is left out without a word.
      types =
        Enum.map(AshEnterprise.Artifacts.all(), &to_string(&1.type)) -- ["decision", "agent"]

      assert Enum.sort(Enum.map(records["not_offered"], & &1["id"])) == Enum.sort(types)
      assert Enum.all?(records["not_offered"], &(&1["why_not"] != ""))

      assert Enum.find(records["not_offered"], &(&1["id"] == "process"))["why_not"] =~
               "only decisions and agent versions"
    end

    test "Nominate takes the exact version from the row, as the person clicking", ctx do
      row = "decision/#{ctx.decision.id}"

      said = %{
        "purpose" => "SYNTHETIC: sorting referrals",
        "positive_case" => "SYNTHETIC: test/triage_test.exs",
        "negative_case" => "SYNTHETIC: never for emergencies"
      }

      click(ctx.ann, @nominate, "library_nominate", "nominate", row, said, "versions")

      assert [nomination] = Library.list_nominations!(as(ctx.ben))
      assert nomination.state == :nominated
      assert nomination.nominated_by_id == ctx.ann.user.id
      assert nomination.content_hash == ctx.decision.content_hash
      assert nomination.version == "1"
    end

    test "without evidence, the right or a readable version, nothing is nominated", ctx do
      said = %{"purpose" => "SYNTHETIC", "positive_case" => "SYNTHETIC", "negative_case" => "x"}
      row = "decision/#{ctx.decision.id}"
      draft = draft!(ctx.admin.tenant, "library.draft")

      for {person, row, said} <- [
            {ctx.ann, row, Map.delete(said, "negative_case")},
            {ctx.cat, row, said},
            {ctx.ann, "decision/#{draft.id}", said},
            {ctx.ann, "decision/#{Ash.UUID.generate()}", said},
            {ctx.ann, "nothing/#{ctx.decision.id}", said},
            {ctx.ann, "not an address", said}
          ] do
        click(person, @nominate, "library_nominate", "nominate", row, said, "versions")
      end

      assert Library.list_nominations!(as(ctx.ben)) == []
      assert page(ctx.cat, @nominate, "library_nominate")["records"]["versions"] == []
    end
  end

  describe "the nominations" do
    test "Review is offered to somebody else, and never to the nominator", ctx do
      nominated!(ctx)

      actions = fn person ->
        [row] = page(person, @nominations, "library_nominations")["records"]
        row["_actions"]
      end

      assert actions.(ctx.ben) == ["review"]
      assert actions.(ctx.ann) == []
      assert actions.(ctx.cat) == []
    end

    # The acts sit at the end of the row, and a wide row puts them out of view.
    test "the list is narrow, and the note's label suits everybody who reads it", ctx do
      nominated!(ctx)
      surface = ctx.ben |> open(@nominations) |> surface("library_nominations")
      [row] = surface["dataModel"]["records"]
      refute Map.has_key?(row, "purpose")
      refute Map.has_key?(row, "nominated_by")

      words = inspect(surface["components"], limit: :infinity)
      assert words =~ "What was checked"
      refute words =~ "What you checked"
    end

    test "a review is recorded with its note, and the nominator's own is refused", ctx do
      %{id: id} = nominated!(ctx)
      said = %{"outcome" => "accepted", "review_note" => "SYNTHETIC: checked"}

      click(ctx.ann, @nominations, "library_nominations", "review", id, said)
      assert Library.get_nomination!(id, as(ctx.ben)).state == :nominated

      click(ctx.ben, @nominations, "library_nominations", "review", id, said)

      assert %{state: :accepted, review_note: "SYNTHETIC: checked", reviewed_by_id: by} =
               Library.get_nomination!(id, as(ctx.ben))

      assert by == ctx.ben.user.id
    end

    test "Offer makes the offer once, for those who may", ctx do
      %{id: id} = accepted!(ctx)
      path = @nominations <> "?q[preset]=accepted"

      row = fn person ->
        [row] = page(person, path, "library_nominations")["records"]
        row
      end

      assert row.(ctx.ann)["_actions"] == ["make_offer"]
      assert row.(ctx.cat)["_actions"] == []

      click(ctx.cat, path, "library_nominations", "make_offer", id)
      assert Library.list_available_offers!(as(ctx.ben)) == []

      click(ctx.ann, path, "library_nominations", "make_offer", id)
      assert [%{nomination_id: ^id}] = Library.list_available_offers!(as(ctx.ben))
      assert row.(ctx.ann)["_actions"] == []
    end
  end

  describe "the Library" do
    test "says when to use a version and when not, and links to it for one who may read it",
         ctx do
      offer = offered!(ctx)
      data = page(ctx.ben, "#{@library}?ctx[offer]=#{offer.id}", "library")

      assert [%{"key" => "library.triage", "_actions" => ["withdraw"]}] = data["records"]
      detail = data["detail"]["offer"]

      assert detail["purpose"] == "SYNTHETIC: sorting referrals"
      assert detail["negative_case"] == "SYNTHETIC: never for emergencies"
      assert detail["positive_case"] == "SYNTHETIC: test/triage_test.exs"
      assert detail["version_href"] =~ ctx.decision.id
    end

    test "an offer does not open the version to one who may not read it, and says so", ctx do
      offer = offered!(ctx)
      data = page(ctx.cat, "#{@library}?ctx[offer]=#{offer.id}", "library")

      assert [%{"_actions" => []}] = data["records"]
      assert data["detail"]["offer"]["version_href"] in [nil, ""]
      assert data["detail"]["offer"]["access_note"] =~ "You may not read this version"
    end

    test "a withdrawn offer leaves the list, and still opens with who, when and why", ctx do
      offer = offered!(ctx)
      said = %{"withdrawal_reason" => "SYNTHETIC: superseded"}

      click(ctx.cat, @library, "library", "withdraw", offer.id, said)
      assert Library.get_offer!(offer.id, as(ctx.ben)).state == :offered

      click(ctx.ben, @library, "library", "withdraw", offer.id, said)
      assert Library.get_offer!(offer.id, as(ctx.ben)).state == :withdrawn

      assert page(ctx.ann, @library, "library")["records"] == []

      data = page(ctx.ann, "#{@library}?ctx[offer]=#{offer.id}", "library")
      detail = data["detail"]["offer"]
      assert detail["withdrawal_reason"] == "SYNTHETIC: superseded"
      assert detail["withdrawn_by"] not in [nil, ""]
      assert detail["withdrawn_at"] not in [nil, ""]
    end

    test "its words are in the language of the page", ctx do
      offer = offered!(ctx)
      path = "#{@library}?ctx[offer]=#{offer.id}"
      french = [{"accept-language", "fr"}]

      surface = ctx.cat |> open(path, french) |> surface("library")
      assert inspect(surface["components"], limit: :infinity) =~ "Quand ne pas l’utiliser"

      assert surface["dataModel"]["detail"]["offer"]["access_note"] =~
               "Vous ne pouvez pas lire cette version"

      records =
        ctx.ann
        |> open(@nominate, french)
        |> surface("library_nominate")
        |> get_in(["dataModel", "records", "not_offered"])

      assert Enum.find(records, &(&1["id"] == "process"))["why_not"] =~ "versions d’agent"
      # A type by the name a person reads, never its key.
      refute inspect(records, limit: :infinity) =~ "rule_set."
      assert Enum.find(records, &(&1["id"] == "rule_set"))["why_not"] =~ "Ensemble de règles"

      # The phone's tab over the list.
      for {path, id} <- [{@library, "library"}, {@nominations, "library_nominations"}] do
        surface = ctx.ann |> open(path, french) |> surface(id)
        assert inspect(surface["components"], limit: :infinity) =~ ~s("Liste")
      end
    end

    test "the notice about using a version is drawn once, and only for an open offer", ctx do
      offer = offered!(ctx)
      surface = ctx.cat |> open("#{@library}?ctx[offer]=#{offer.id}") |> surface("library")

      assert [notice] =
               Enum.filter(surface["components"], &(&1["component"] == "alertBanner"))

      # Everything that names it, by the id it is drawn from.
      others = Enum.reject(surface["components"], &(&1["id"] == notice["id"]))

      assert [_once] =
               Enum.filter(others, &(inspect(&1, limit: :infinity) =~ inspect(notice["id"])))

      assert surface["dataModel"]["detail"]["offer"]["access_known"] == true
      refute page(ctx.cat, @library, "library")["detail"]["offer"]["access_known"]
    end

    test "another tenant sees none of it", ctx do
      offer = offered!(ctx)
      other = DailyFixtures.tenant!()

      data = page(other, "#{@library}?ctx[offer]=#{offer.id}", "library")
      assert data["records"] == []
      refute inspect(data, limit: :infinity) =~ "library.triage"
      assert page(other, @nominations, "library_nominations")["records"] == []
      assert page(other, @nominate, "library_nominate")["records"]["versions"] == []
    end
  end
end
