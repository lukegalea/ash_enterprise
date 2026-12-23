defmodule AshEnterprise.Journeys.BreachReview do
  @moduledoc """
  The findings ledger as a reviewer reads it: which control one customer breaches,
  which control could not be evaluated, and why.

  A reading journey: the surface is read-only, and the whole of a finding's "why" is
  in its row, so no step opens a record or changes one. What it shows is what
  `ash_rules` said, through `ash_compliance`'s projector, about the facts the world
  recorded (`AshEnterprise.Journeys.World.Finding`).

  The figures are taken after sorting by control id. In the surface's default order
  rows of equal status fall in the order of their random primary keys, so a figure of
  it would differ between runs.
  """

  use AshJourneys.Journeys,
    gettext: AshEnterpriseWeb.Gettext,
    surfaces: AshEnterprise.Journeys.Surfaces,
    personas: AshEnterprise.Journeys.Personas,
    world: AshEnterprise.Journeys.World

  journey :see_why_a_control_is_breached do
    version(1)
    purpose [:docs, :acceptance, :regression]
    kind :how_to
    title "See why a control is breached"
    goal("Know which control a customer breaches or cannot be judged on, and why.")

    outcome(
      "The breach and the missing evidence are each named, with the control they fall under."
    )

    locales([:en, :fr])
    metadata(packages: ["ash_rules", "ash_compliance", "ash_events_projections", "ash_a2ui"])

    persona(:reviewer, :tenant_admin)

    world(
      bind: [
        reviewer: {:tenant_admin, "admin"},
        breach: {:finding, "kyc.sanctions"},
        unknown: {:finding, "kyc.identity"}
      ],
      clock: ~U[2026-03-02 09:00:00Z],
      timestamps: [reviewer: [created_on: {0, :minute}]]
    )

    step :open_the_findings, as: :reviewer do
      open(:findings)
      expect(record: {:breach, status: :noncompliant})
      expect(record: {:unknown, status: :unknown})

      say(
        "Open %{surface}. A set of written rules has judged one customer's review, and each row is the answer for one control.",
        surface: ui(:findings)
      )
    end

    step :list_them_by_control, as: :reviewer do
      sort("table.sort.control_id", :asc)

      figure(:ledger,
        frame: :page,
        mask: [{:as_of, width: "6rem"}, {:attention_read_at, width: "6rem"}]
      )

      say(
        "Sort by the control's id to go through them one by one. Most controls are met and say that no violation was observed."
      )
    end

    step :read_the_breach, as: :reviewer do
      expect(record: {:breach, status: :noncompliant, severity: :critical, breach_count: 1})

      figure(:breach, frame: {:row, :breach})

      say(
        "The sanctions control is breached. Its row gives the severity and the reason: the sanctions screening has not cleared."
      )
    end

    step :read_the_missing_evidence, as: :reviewer do
      expect(record: {:unknown, status: :unknown, breach_count: 0})

      figure(:cannot_evaluate, frame: {:row, :unknown})

      say(
        "Nobody recorded whether this customer's identity was confirmed. The rules do not count that as a pass: the control reads as unknown and names the missing fact."
      )
    end
  end
end
