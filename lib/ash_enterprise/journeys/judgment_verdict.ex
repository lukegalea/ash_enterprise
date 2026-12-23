defmodule AshEnterprise.Journeys.JudgmentVerdict do
  @moduledoc """
  The verdicts queue, as a reviewer works it: an assistant's reply was judged
  against a house-style standard, the model's answer fell between the certain
  bands, and a person decides it.

  NOT REGISTERED in `config :ash_journeys, journeys:`, because the runner cannot
  walk its last step yet. Register it once both gaps below are closed.

  # GAP: prompt values on a journey's `row_action` (lukegalea/ash_journeys; no
  # issue opened yet). "Record verdict" asks for an answer and a reason
  # (`prompt_fields`), and `AshBrowserTests.Journeys` performs a row action with
  # no inputs, so the step raises before it clicks confirm.
  #
  # GAP: proof of a generic action's result (lukegalea/ash_journeys; no issue
  # opened yet). `:record_verdict` changes no attribute of the bound banding, so
  # `expect record:` has nothing to check, and AshEvents writes no row for a
  # generic action, so the host's `audit:` proof finds none under the banding:
  # the rows are on the `HumanVerdict` and the admitted fact.
  """

  use AshJourneys.Journeys,
    gettext: AshEnterpriseWeb.Gettext,
    surfaces: AshEnterprise.Journeys.Surfaces,
    personas: AshEnterprise.Journeys.Personas,
    world: AshEnterprise.Journeys.World

  journey :settle_an_uncertain_judgment do
    version(1)
    purpose [:docs, :acceptance, :regression]
    kind :how_to
    title "Settle an uncertain judgment"
    goal("A judgment the model could not decide gets a person's verdict.")
    outcome("The reviewer's yes or no is recorded, and the judgment leaves the queue.")
    locales([:en, :fr])

    persona(:reviewer, :tenant_admin)

    world(
      bind: [
        reviewer: {:tenant_admin, "reviewer"},
        judgment: {:review_judgment, "launch-update"}
      ],
      clock: ~U[2026-03-02 09:00:00Z],
      timestamps: [
        reviewer: [created_on: {0, :minute}],
        judgment: [banded_at: {30, :minute}]
      ]
    )

    step :open_the_queue, as: :reviewer do
      open(:judgment_verdicts)
      figure(:queue, frame: :page)

      say(
        "Open %{surface}. A model has answered a question about a piece of work, but not surely enough to count, so it waits here for a person.",
        surface: ui(:judgment_verdicts)
      )
    end

    step :read_the_question_and_the_evidence, as: :reviewer do
      open_row("table", on: :judgment)
      figure(:question_and_evidence, frame: :page)

      say(
        "Choose a judgment to read the question, the text the model judged, and how strongly it leaned."
      )
    end

    step :record_the_verdict, as: :reviewer do
      row_action("table.record_verdict", on: :judgment, confirm: true)

      expect(
        trace: [:handle_event, {:ash_action, :record_verdict}],
        one_correlation: true,
        audit: true
      )

      figure(:recorded, frame: {:table, "table"})

      say(
        "Press %{action}, answer yes or no, and say why. Your answer, not the model's, is what counts.",
        action: ui({:row_action, "table.record_verdict"})
      )
    end
  end
end
