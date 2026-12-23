defmodule AshEnterprise.Journeys.Manuals do
  @moduledoc """
  The application's manual: every journey this application declares, in the
  order `config :ash_journeys, journeys: [...]` lists them, as one PDF per locale
  for the people who use and administer it (`AshJourneys.Manual`).

  It is derived, never approved (ADR 0086, amendment of 2026-12-01). It says only
  what the journeys' approved runs recorded, `mix ash_journeys.manual` renders it
  to `priv/journeys/manuals/administrators/<locale>.pdf` with the carlito theme
  (`AshEnterprise.Documents.Paper`), and `mix ash_journeys.manual --check` fails
  when a journey is approved again or anything the PDFs are made from moves. The
  title and the persona labels are msgids in the `journeys` domain, translated
  like the journeys' own text.

  `journeys` names the configured journeys by hand, because the DSL takes a
  literal list. `AshEnterprise.Journeys.ManualsTest` fails when it differs from
  the configured journeys or their order, so a journey added to config is not
  silently left out of the manual.
  """

  use AshJourneys.Manual

  manual :administrators do
    title "Working with the application"

    journeys [
      :revoke_a_leavers_access,
      :create_and_rename_a_team,
      :decide_a_match_candidate,
      :approve_a_waiting_task,
      :see_why_a_control_is_breached,
      :check_an_agents_mission,
      :work_with_the_old_systems_people,
      :read_an_uncertain_judgment,
      :acknowledge_a_policy
    ]

    locales [:en, :fr]
    persona :admin, "Administrator"
    persona :steward, "Steward"
    persona :leaver, "The person leaving"
    persona :reviewer, "Reviewer"
    persona :owner, "The person asked"
    persona :dana, "The person signing"
  end
end
