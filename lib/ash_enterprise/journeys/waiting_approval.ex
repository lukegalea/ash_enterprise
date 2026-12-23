defmodule AshEnterprise.Journeys.WaitingApproval do
  @moduledoc """
  A task a process put on a person, decided: the morning brief's process composes the
  draft, opens an approval task on its owner and waits; the owner sees it in Approvals,
  reads the brief's row on Today and approves it there.

  Today's **Approve** decides that same open task (`AshEnterprise.Agents.BriefDecision`).
  The journey does not use Approvals' own Approve, or My tasks' Complete: both ask for a
  comment first, which the journey runner cannot fill, and their grouped tables declare no
  row frame, so a tour cannot point into them.

  The browser tier walks it in English and French
  (`test/e2e/journeys/journeys_test.exs`), and only an approved passing run of it is
  published (`priv/journeys/`, `mix ash_journeys.approve`). What it says is what that run
  proved:

    * the task the process opened is listed in Approvals, and Today shows the brief
      waiting for approval, with its outline;
    * approving is traced from the server's event to the `approve` action under one
      correlation id, and that correlation id wrote the brief's audit row;
    * the process recorded the decision on the brief and completed the task, and
      Approvals no longer lists it.
  """

  use AshJourneys.Journeys,
    gettext: AshEnterpriseWeb.Gettext,
    surfaces: AshEnterprise.Journeys.Surfaces,
    personas: AshEnterprise.Journeys.Personas,
    world: AshEnterprise.Journeys.World

  journey :approve_a_waiting_task do
    version(1)
    purpose [:docs, :acceptance, :regression]
    kind :how_to
    title "Approve a waiting task"
    goal("The draft a process is holding for you gets your decision.")
    outcome("The morning brief is approved and its task is done.")
    locales([:en, :fr])

    metadata packages: ["ash_a2ui", "ash_bpmn", "ash_events_chain"]

    persona(:owner, :tenant_admin)

    world(
      bind: [
        owner: {:tenant_admin, "admin"},
        brief: {:morning_brief, "Monday"},
        task: {:brief_approval, "Monday"}
      ],
      clock: ~U[2026-03-02 09:00:00Z],
      timestamps: [owner: [created_on: {0, :minute}]]
    )

    step :see_what_is_waiting, as: :owner do
      open(:approvals)

      figure(:waiting,
        frame: :page,
        mask: [
          {:waiting_since, width: "14rem"},
          {:as_of, width: "6rem"},
          {:read_at, width: "6rem"}
        ]
      )

      say(
        "A process drafted your morning brief, then stopped to ask you. Open %{surface}: each task waiting on your decision is listed here.",
        surface: ui(:approvals)
      )
    end

    step :read_what_it_is_about, as: :owner do
      open(:today)
      open_row("brief", on: :brief)

      figure(:brief, frame: {:table, "brief"})

      say(
        "Open %{surface} to see what you are asked about, and choose the brief. It waits for your approval, and its outline counts the meetings it covers and the hours they span.",
        surface: ui(:today)
      )
    end

    step :approve_it, as: :owner do
      row_action("brief.approve", on: :brief)

      expect(
        trace: [:handle_event, {:ash_action, :approve}],
        one_correlation: true,
        audit: true
      )

      expect(record: {:brief, status: :approved})
      expect(record: {:task, status: :completed, outcome: "approved"})
      figure(:approved, frame: {:table, "brief"})

      say(
        "Choose %{action}. It decides the same waiting task, and the process records your decision on the brief.",
        action: ui({:row_action, "brief.approve"})
      )
    end

    step :nothing_left_waiting, as: :owner do
      open(:approvals)

      # The emptied list is the proof that the task has left it. Capturing it also
      # waits for the LiveView to connect and the attention badge to be read, so the
      # test does not end while the page is still mounting.
      figure(:emptied,
        frame: :page,
        mask: [{:as_of, width: "6rem"}, {:read_at, width: "6rem"}]
      )

      say("Back in %{surface}, the task has left your list: it is done.",
        surface: ui(:approvals)
      )
    end
  end
end
