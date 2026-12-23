defmodule AshEnterprise.Journeys.World.Mission do
  @moduledoc """
  A mission of the licence reader a journey's steps can open by name, at one of three places
  a mission can be found in: `"waiting"` (its run waits for a person to review it), `"done"`
  (every criterion met) and `"draft"` (written, not approved).

  The mission is defined and approved, and its run started, through the production actions;
  a director other than the bound administrator approves it, so the administrator may review
  its criteria. No model is called: how a run ended is written onto its row, as
  `AshEnterprise.Test.Execution.Missions.ended!/4` writes it for the tests. The licence
  reader is published under four eyes first, and `ont_missions` is turned on for the world's
  organization only.
  """

  @behaviour AshEnterprise.Journeys.World.Record

  use Gettext, backend: AshEnterpriseWeb.Gettext

  require Ash.Query

  alias AshAgent.Mission.Approval
  alias AshEnterprise.Credentialing.{LicenceDemoData, LicenceReader}
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.Missions
  alias AshEnterprise.Flags
  alias AshEnterprise.Platform.DemoData
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Security
  alias AshEnterprise.Security.ActorContext

  @director "director"
  # When the run was started. A figure shows it, so it is not the clock of the test.
  @ran_at ~U[2026-03-02 09:05:00Z]

  @read "licence_document_read_text"
  @activate "credential_request_activation"

  @may_read %{"actions" => ["AshEnterprise.Credentialing.LicenceDocument.read_text"]}

  @impl true
  def prepare!(%{tenant: tenant, admin: admin}) do
    Flags.set_flag!("ont_missions", %{state: :on}, as(admin, tenant))
  end

  @impl true
  def seed!(name, %{tenant: tenant, admin: admin, root: root}) do
    director = director!(tenant, root)
    version = published!(tenant, admin, director)
    {goal, criteria, place} = mission(name)

    draft =
      Execution.define_mission!(
        %{
          goal_item: goal,
          criteria: criteria,
          criteria_lock: Missions.criteria_lock(criteria),
          agent_key: version.key,
          agent_version_id: version.id,
          max_output_tokens: 2_000,
          max_tool_calls: 4,
          write_scope: @may_read,
          deadline: 3_600
        },
        as(admin, tenant)
      )

    if place == :draft do
      draft
    else
      approved =
        Execution.approve_mission!(draft, Approval.shown_digest(draft), as(director, tenant))

      ran!(approved, place, admin, tenant)
      approved
    end
  end

  # The goals and criteria are the demo's own (`AshEnterprise.Execution.Missions.DemoData`),
  # so the catalog has them in the reader's language.
  defp mission("waiting"),
    do:
      {dgettext_noop("missions", "Sum up a licence for the coordinator"),
       [reads(), leaves(), plain()], :waiting}

  defp mission("done"),
    do:
      {dgettext_noop("missions", "Read a licence without changing anything"), [reads(), leaves()],
       :done}

  defp mission("draft"),
    do: {dgettext_noop("missions", "Compare two register extracts"), [reads(), plain()], :draft}

  defp reads,
    do:
      observed(
        "both-read",
        dgettext_noop("missions", "The agent reads the documents"),
        "tool_called",
        @read
      )

  defp leaves,
    do:
      observed(
        "asks-nothing",
        dgettext_noop("missions", "It asks for no activation"),
        "tool_not_called",
        @activate
      )

  # Nothing observes it: a judge or a person decides.
  defp plain,
    do: criterion("plain", dgettext_noop("missions", "A coordinator can follow its answer"), %{})

  defp observed(id, wording, type, target),
    do: criterion(id, wording, %{"observe" => [%{"type" => type, "target" => target}]})

  defp criterion(id, wording, more),
    do: Map.merge(%{"id" => id, "version" => 1, "wording" => wording}, more)

  defp ran!(mission, place, admin, tenant) do
    run =
      Execution.start_agent_run!(
        LicenceReader.key(),
        "SYNTHETIC: read the certificate and the register extract.",
        %{mission_id: mission.id},
        as(admin, tenant)
      )

    entries =
      for criterion <- mission.criteria do
        %{
          "id" => criterion["id"],
          "version" => criterion["version"],
          "verdict" => if(criterion["observe"], do: "met", else: "insufficient"),
          "reasons" => []
        }
      end

    ended =
      case place do
        :waiting -> %{status: :waiting, blocked_on: :review}
        :done -> %{status: :completed}
      end

    Ash.Seed.update!(
      run,
      Map.merge(ended, %{
        created_on: @ran_at,
        verdict: %{
          "verdict" => "recorded",
          "criteria_lock" => mission.criteria_lock,
          "criteria" => entries
        }
      })
    )
  end

  # The second administrator: an agent is published, and here a mission approved, by someone
  # other than the person who asks.
  defp director!(tenant, root) do
    actor = SystemActor.seed()
    email = AshEnterprise.Journeys.World.email(@director)
    password = Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)
    director = DemoData.ensure_user!(email, root, tenant, password)

    role =
      Security.Role
      |> Ash.Query.filter(name == "Administrator")
      |> Ash.read_one!(actor: actor, tenant: tenant)

    DemoData.ensure_user_role!(director, role, root, tenant, actor)
    director
  end

  defp published!(tenant, admin, director) do
    case Execution.latest_published_agent_version(LicenceReader.key(),
           authorize?: false,
           tenant: tenant
         ) do
      {:ok, %{} = version} ->
        version

      _none ->
        version = LicenceDemoData.publish!(LicenceReader, admin, director, tenant)

        Security.AgentStartGrant.grant!(
          %{agent_key: LicenceReader.key(), principal_id: admin.id, principal_type: :user},
          as(admin, tenant)
        )

        version
    end
  end

  defp as(user, tenant),
    do: [
      actor: ActorContext.attach(user, ActorContext.build(user, tenant: tenant)),
      tenant: tenant
    ]
end
