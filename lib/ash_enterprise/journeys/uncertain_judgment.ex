defmodule AshEnterprise.Journeys.UncertainJudgment do
  @moduledoc """
  The verdicts queue, as a reviewer reads it: an assistant's reply was judged against a
  written standard, the model's answer fell between the certain bands, and it waits for a
  person.

  A reading journey: it stops before the verdict.

  # GAP: prompt values on a journey's `row_action` (lukegalea/ash_journeys#53), and proof
  # of a generic action's result (lukegalea/ash_journeys#80). "Record verdict" asks for an
  # answer and a reason, and writes them on a `HumanVerdict`, not on the row pressed.
  """

  use AshJourneys.Journeys,
    gettext: AshEnterpriseWeb.Gettext,
    surfaces: AshEnterprise.Journeys.Surfaces,
    personas: AshEnterprise.Journeys.Personas,
    world: AshEnterprise.Journeys.World

  journey :read_an_uncertain_judgment do
    version(1)
    purpose [:docs, :acceptance, :regression]
    kind :how_to
    title "Read an uncertain judgment"
    goal("Know what a model was asked, what it read, and why its answer is not enough.")
    outcome("The reviewer has what they need to answer for themselves.")
    locales([:en, :fr])
    metadata(packages: ["ash_judgments", "ash_decisions", "ash_a2ui"])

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
      figure(:queue, frame: :page, mask: [{:as_of, width: "6rem"}, {:read_at, width: "6rem"}])

      say(
        "Open %{surface}. A model has answered a question about a piece of work, but not surely enough to count, so it waits here for a person.",
        surface: ui(:judgment_verdicts)
      )
    end

    step :read_the_question_and_the_evidence, as: :reviewer do
      open_row("table", on: :judgment)

      figure(:question_and_evidence,
        frame: :page,
        mask: [{:as_of, width: "6rem"}, {:read_at, width: "6rem"}]
      )

      say(
        "Choose a judgment to read the question, the text the model judged, and how strongly it leaned. %{action} is where your own answer goes.",
        action: ui({:row_action, "table.record_verdict"})
      )
    end
  end
end
