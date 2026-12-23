defmodule AshEnterprise.Journeys.PolicyAcknowledgement do
  @moduledoc """
  Acknowledging a policy, as the person asked to do it: find the request, open
  the documents, read them, agree to sign electronically, and acknowledge.

  The browser tier walks it in English and French
  (`test/e2e/journeys/journeys_test.exs`), and only an approved passing run of
  it is published (`priv/journeys/`, `mix ash_journeys.approve`). What it says
  is what that run proves:

    * each act (open, agree, acknowledge) is traced from the server's event to
      the signer's own action under one correlation id, which wrote the audit
      row for the signer;
    * acknowledging also completes the request: the trace runs from `sign`
      through `advance` to the `record` that writes the completion record, and
      the request reads completed;
    * the person's row keeps the fingerprint of the documents they were shown.
  """

  # What the signer's row keeps: the fingerprint of the one document shown
  # (`AshSignatures.Digest.shown/1` over the SHA-256 of the world's policy text).
  @shown "9bfa8a81523f41a8b3e39ee21a2be2320ccd44a80703e8b79b3e3a9d4796adb6"

  use AshJourneys.Journeys,
    gettext: AshEnterpriseWeb.Gettext,
    surfaces: AshEnterprise.Journeys.Surfaces,
    personas: AshEnterprise.Journeys.Personas,
    world: AshEnterprise.Journeys.World

  journey :acknowledge_a_policy do
    version(1)
    purpose [:docs, :acceptance, :regression]
    kind :how_to
    title "Acknowledge a policy"
    goal("The person asked has read the policy and put on record that they did.")

    outcome(
      "The request is completed, and the application keeps a record of what the person was shown and when they acknowledged it."
    )

    locales([:en, :fr])
    metadata packages: ["ash_signatures", "ash_evidence", "ash_a2ui", "ash_events"]

    persona(:dana, :member)

    world(
      bind: [
        admin: {:tenant_admin, "admin"},
        dana: {:member, "dana"},
        asked: {:acknowledgement, "dana"},
        request: {:acknowledgement_request, "dana"}
      ],
      clock: ~U[2026-03-02 09:00:00Z],
      timestamps: [asked: [notified_at: {0, :minute}]]
    )

    step :find_the_request, as: :dana do
      open(:acknowledgements)
      figure(:asked, frame: :page, mask: [{:read_at, width: "6rem"}, {:as_of, width: "6rem"}])

      say(
        "Open %{surface}. It lists only what you yourself have been asked to read, and here one policy is waiting.",
        surface: ui(:acknowledgements)
      )
    end

    step :open_the_documents, as: :dana do
      row_action("requests.view", on: :asked)
      open_row("requests", on: :asked)

      expect(
        trace: [:handle_event, {:ash_action, :view}],
        one_correlation: true,
        audit: true
      )

      expect(record: {:asked, status: :viewed})
      figure(:reading, frame: :page, mask: [{:read_at, width: "6rem"}, {:as_of, width: "6rem"}])

      say(
        "Press %{action}, then choose the request. The application notes that you opened it, and shows the policy beside the list with a fingerprint of its exact text.",
        action: ui({:row_action, "requests.view"})
      )
    end

    step :agree_to_sign_electronically, as: :dana do
      row_action("requests.consent", on: :asked)

      expect(
        trace: [:handle_event, {:ash_action, :consent}],
        one_correlation: true,
        audit: true
      )

      expect(record: {:asked, status: :viewed})

      say(
        "Read it, then press %{action} to agree to acknowledge electronically. You cannot acknowledge before you have agreed.",
        action: ui({:row_action, "requests.consent"})
      )
    end

    step :acknowledge_the_policy, as: :dana do
      row_action("requests.sign", on: :asked)

      expect(
        trace: [
          :handle_event,
          {:ash_action, :sign},
          {:ash_action, :advance},
          {:ash_action, :record}
        ],
        one_correlation: true,
        audit: true
      )

      expect(record: {:asked, status: :signed, shown_sha256: @shown})
      expect(record: {:request, status: :completed})

      say(
        "Press %{action}. Your acknowledgement is recorded with the fingerprint of what you were shown, and the request closes with a completion record.",
        action: ui({:row_action, "requests.sign"})
      )
    end

    step :look_at_what_was_recorded, as: :dana do
      open(:acknowledgements)
      open_row("requests", on: :asked)

      figure(:acknowledged,
        frame: :page,
        mask: [{:acted_at, width: "8rem"}, {:read_at, width: "6rem"}, {:as_of, width: "6rem"}]
      )

      say(
        "Come back to %{surface} at any time and choose the request: it reads signed, with the date and the text you acknowledged.",
        surface: ui(:acknowledgements)
      )
    end
  end
end
