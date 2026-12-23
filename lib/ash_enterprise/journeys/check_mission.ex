defmodule AshEnterprise.Journeys.CheckMission do
  @moduledoc """
  A person looks at an agent's mission: the list of missions and where each stands, then one
  mission that waits, with its limits, its criteria and what a person is offered on each.

  It reads only. The page offers **Accept** and **Waive** on a criterion, and each asks for a
  reason in a prompt, which a journey's `row_action` cannot fill
  (GAP: lukegalea/ash_journeys, row actions with prompt fields), so the journey shows the
  offer and does not take it.
  """

  use AshJourneys.Journeys,
    gettext: AshEnterpriseWeb.Gettext,
    surfaces: AshEnterprise.Journeys.Surfaces,
    personas: AshEnterprise.Journeys.Personas,
    world: AshEnterprise.Journeys.World

  journey :check_an_agents_mission do
    version(1)
    purpose [:docs, :acceptance, :regression]
    kind :how_to
    title "Check an agent's mission"
    goal("See what an agent was asked to do, how far it got, and what waits for you.")

    outcome(
      "You know which mission waits for a person, what was met, and what only a person can settle."
    )

    locales([:en, :fr])

    persona(:reviewer, :tenant_admin)

    world(
      bind: [
        reviewer: {:tenant_admin, "reviewer"},
        waiting: {:mission, "waiting"},
        done: {:mission, "done"},
        draft: {:mission, "draft"}
      ],
      clock: ~U[2026-03-02 09:00:00Z],
      timestamps: [
        reviewer: [created_on: {0, :minute}],
        waiting: [created_on: {0, :minute}, approved_at: {2, :minute}],
        done: [created_on: {-60, :minute}, approved_at: {-58, :minute}],
        draft: [created_on: {-120, :minute}]
      ]
    )

    metadata(packages: ["ash_agent", "ash_acceptance", "ash_a2ui"])

    step :see_the_missions, as: :reviewer do
      open(:missions)

      figure(:missions,
        frame: :page,
        mask: [{:as_of, width: "6rem"}, {:attention_read_at, width: "6rem"}]
      )

      say(
        "Open %{surface}. A mission is a piece of work given to an AI agent, with a goal and the checks that say when it is done. Each shows where it stands, and what waits for a person comes first.",
        surface: ui(:missions)
      )
    end

    step :open_the_one_that_waits, as: :reviewer do
      open(:mission, mission: :waiting)

      figure(:mission,
        frame: :page,
        mask: [{:as_of, width: "6rem"}, {:attention_read_at, width: "6rem"}]
      )

      say(
        "Open the mission that waits. At the top: what it waits for, which agent does the work, when a person approved it, and the limits a run may not go past."
      )
    end

    step :read_what_was_checked, as: :reviewer do
      figure(:criteria, frame: {:table, "criteria"})

      say(
        "Each criterion says what was found. A check of the run's record can settle some. Where nothing could, the mission does not count it as met: a person has to look."
      )
    end

    step :decide_what_only_you_can, as: :reviewer do
      say(
        "You decide: %{accept} confirms what a check found, and %{waive} records why you go on without knowing. The agent cannot do either, and the person who approved the mission cannot either.",
        accept: ui({:row_action, "criteria.accept"}),
        waive: ui({:row_action, "criteria.waive"})
      )
    end
  end
end
