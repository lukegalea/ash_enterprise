defmodule AshEnterprise.Journeys.Decisions do
  @moduledoc """
  The decision catalogue, as the person who builds the organization's processes
  reads it: which decisions the processes ask, which version of one answers, what
  its rules say, and what it answers for a case.

  The pages are hand-written LiveViews and the `ash_decisions` editor and trial,
  not A2UI surfaces, so the steps name their controls through a DOM anchor manifest
  (`decision_anchors.json`). Nothing here changes a record: a trial records nothing.

  The world (`AshEnterprise.Journeys.World.Decision`) has the organization run its
  own version of `access_request.risk`, asking 80 characters of justification where
  the platform's asks 40.
  """

  use AshJourneys.Journeys,
    gettext: AshEnterpriseWeb.Gettext,
    apps: [
      pages: [
        surfaces: AshEnterprise.Journeys.Surfaces,
        anchors:
          {AshJourneys.Anchors.Dom,
           manifest: "lib/ash_enterprise/journeys/decision_anchors.json",
           translate: {AshEnterprise.Journeys.DecisionNames, :name}}
      ]
    ],
    default_app: :pages,
    personas: AshEnterprise.Journeys.Personas,
    world: AshEnterprise.Journeys.World

  journey :read_the_decision_a_process_asks do
    version(1)
    purpose [:docs, :acceptance, :regression]
    kind :how_to
    title "Read the decision a process asks"

    goal(
      "Find a decision your processes ask, see which version answers, read its rules, and try a case on it."
    )

    outcome(
      "The builder knows which version of the decision answers, what its rules are, and what it says for a case."
    )

    locales([:en, :fr])
    metadata packages: ["ash_decisions"]

    persona(:builder, :tenant_admin)

    world(
      bind: [
        builder: {:tenant_admin, "builder"},
        risk: {:decision, "access_request.risk"}
      ]
    )

    step :find_the_decision, as: :builder do
      # The page's name is written into the sentence: `ui/1` resolves a label only
      # from an A2UI surface's manifest, and this page has none.
      open(:decisions)
      expect(text: {"catalog.own_row", "v1"})

      figure(:catalog,
        frame: :page,
        mask: [{:as_of, width: "6rem"}, {:read_at, width: "6rem"}]
      )

      say(
        "Open Decisions. A process does not hold its own rules: it asks a decision by name. Each row says which version answers, and whether it is the platform's or your own."
      )
    end

    step :read_its_rules, as: :builder do
      click("catalog.open_editor")
      click("editor.table_tab")
      expect(text: {"editor.privileged", "privileged"})
      expect(text: {"editor.threshold_low", "low"})
      # GAP: no figure. In the dark theme the editor draws every other rule dark on dark
      # (lukegalea/ash_decisions#42).

      say(
        "Your organization's own version of the access request decision opens as a table. Each row is a rule: when the inputs match, the output is the risk."
      )
    end

    step :open_a_trial, as: :builder do
      open(:decisions)
      click("catalog.try")
      expect(text: {"trial.version", "1"})
      fill("trial.tier", with: "elevated")
      fill("trial.length", with: "50")
      click("trial.submit")
      expect(text: {"trial.result", ""})
      figure(:answer, frame: :page, mask: [{:read_at, width: "6rem"}])

      say(
        "Try a case before you rely on the rules: an elevated role with a justification of 50 characters. The page shows the answer and the rule that gave it, and records nothing."
      )
    end
  end
end
