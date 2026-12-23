defmodule AshEnterprise.Journeys.AudienceTest do
  @moduledoc """
  Who a guide admits when its main persona acts on no surface: the readers who can
  open every surface it opens, and nobody when it opens none either. And the guides
  of the approved journeys keep the audience they had: each is decided by the
  surfaces its main persona acts on, for the personas the journeys' world seeds.

  The tests configure `AshEnterprise.Test.ReadingJourneys` beside the application's
  journeys, for their own process tree (`ScopedEnv.Test`).

  SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: true

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3]

  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Journeys.Audience
  alias AshEnterprise.Test.ReadingJourneys
  alias AshJourneys.Lock

  @opens_only "look_over_the_audit_trail"
  @no_step "watch_someone_sign_in"

  setup do
    admin = tenant!()

    %{
      admin: admin,
      # No grants: the audit trail's door stays shut.
      reader: member!(admin, "Reader", []),
      # The audit trail's door needs a read grant on the event log.
      auditor: member!(admin, "Auditor", [{EventLog, :read, :global}])
    }
  end

  defp configure_journeys!(modules), do: ScopedEnv.Test.put_env(:ash_journeys, :journeys, modules)

  describe "a main persona that acts on no surface" do
    setup do
      configure_journeys!(Application.get_env(:ash_journeys, :journeys) ++ [ReadingJourneys])
    end

    test "is not a guide for everyone: a reader who cannot open the audit trail is refused",
         %{reader: reader} do
      {:ok, declared} = Lock.declared()

      assert Audience.acts_on(declared[@opens_only]) == {:ok, []}
      refute Audience.admits?(@opens_only, reader.actor)
      refute @opens_only in Audience.ids(reader.actor)
    end

    test "falls back to the surfaces it opens, admitting exactly who can open them all",
         %{admin: admin, reader: reader, auditor: auditor} do
      {:ok, declared} = Lock.declared()

      assert Audience.surfaces(declared[@opens_only]) == {:ok, ["audit"]}
      assert Audience.admits?(@opens_only, auditor.actor)
      assert Audience.admits?(@opens_only, admin.actor)
      refute Audience.admits?(@opens_only, reader.actor)
      refute Audience.admits?(@opens_only, nil)
    end

    test "admits nobody when it opens no surface either", %{
      admin: admin,
      reader: reader,
      auditor: auditor
    } do
      {:ok, declared} = Lock.declared()

      assert Audience.acts_on(declared[@no_step]) == {:ok, []}
      assert Audience.surfaces(declared[@no_step]) == {:ok, []}

      for actor <- [admin.actor, reader.actor, auditor.actor] do
        refute Audience.admits?(@no_step, actor)
        refute @no_step in Audience.ids(actor)
      end
    end

    test "a journey that is not configured admits nobody", %{admin: admin} do
      refute Audience.admits?("not_a_journey", admin.actor)
    end
  end

  test "the approved journeys' guides admit the seeded personas they admitted before",
       %{admin: admin, reader: reader} do
    {:ok, lock} = Lock.read(Application.app_dir(:ash_enterprise))
    {:ok, declared} = Lock.declared()

    # The world seeds a :tenant_admin and a :member (AshEnterprise.Journeys.Personas).
    # A guide whose main persona acts on a surface is decided by that. A reading
    # journey acts on none, and falls back to the surfaces it opens.
    audiences =
      for id <- lock.journeys |> Map.keys() |> Enum.sort(), into: %{} do
        assert {:ok, acts_on} = Audience.acts_on(declared[id])
        assert {:ok, [_ | _] = surfaces} = Audience.surfaces(declared[id])
        assert acts_on in [[], surfaces]

        {id,
         %{
           surfaces: surfaces,
           tenant_admin: Audience.admits?(id, admin.actor),
           member: Audience.admits?(id, reader.actor)
         }}
      end

    # Missions is behind the `ont_missions` flag, off in this tenant: its guide is
    # hidden wherever the page is.
    assert audiences == %{
             "acknowledge_a_policy" => %{
               surfaces: ["acknowledgements"],
               tenant_admin: true,
               member: true
             },
             "approve_a_waiting_task" => %{
               surfaces: ["today"],
               tenant_admin: true,
               member: true
             },
             "check_an_agents_mission" => %{
               surfaces: ["mission", "missions"],
               tenant_admin: false,
               member: false
             },
             "create_and_rename_a_team" => %{
               surfaces: ["teams"],
               tenant_admin: true,
               member: true
             },
             "decide_a_match_candidate" => %{
               surfaces: ["steward"],
               tenant_admin: true,
               member: true
             },
             "read_an_uncertain_judgment" => %{
               surfaces: ["judgment_verdicts"],
               tenant_admin: true,
               member: true
             },
             "revoke_a_leavers_access" => %{
               surfaces: ["users"],
               tenant_admin: true,
               member: true
             },
             "see_why_a_control_is_breached" => %{
               surfaces: ["findings"],
               tenant_admin: true,
               member: false
             },
             "work_with_the_old_systems_people" => %{
               surfaces: ["legacy_users"],
               tenant_admin: true,
               member: true
             }
           }
  end
end
