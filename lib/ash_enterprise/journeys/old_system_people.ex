defmodule AshEnterprise.Journeys.OldSystemPeople do
  @moduledoc """
  The old system's people, opened inside the new application: the list, one person
  found by name, and the old data's own flaw on show.

  `AshEnterprise.Legacy.User` reads `legacy.users` through a compatibility view that
  `ash_strangler` declares and generates. The surface only reads, so no step here
  changes anything; each step that names a person checks what the view answers for
  them.
  """

  use AshJourneys.Journeys,
    gettext: AshEnterpriseWeb.Gettext,
    surfaces: AshEnterprise.Journeys.Surfaces,
    personas: AshEnterprise.Journeys.Personas,
    world: AshEnterprise.Journeys.World

  journey :work_with_the_old_systems_people do
    version(1)
    purpose [:docs, :acceptance, :regression]
    kind :how_to
    title "Work with the old system's people"
    goal("The people of the old system are found and read inside the new application.")
    outcome("A person of the old system is on screen as a record, with nothing moved.")
    locales([:en, :fr])
    metadata(packages: ["ash_strangler", "ash_a2ui", "ash_platform"])

    persona(:admin, :tenant_admin)

    world(
      bind: [
        admin: {:tenant_admin, "admin"},
        li: {:legacy_person, "lfeng"},
        first_dana: {:legacy_person, "dana.k"},
        second_dana: {:legacy_person, "dkowalczyk"}
      ]
    )

    step :open_the_old_systems_people, as: :admin do
      open(:legacy_users)
      figure(:people, frame: :page, mask: [{:read_at, width: "7rem"}])

      say(
        "Open %{surface}. These people are still in the old system's database. This application reads them there, through a database view, and lists them like records of its own.",
        surface: ui(:legacy_users)
      )
    end

    step :find_one_person, as: :admin do
      search("table", "Feng")
      expect(record: {:li, legacy_id: 9, full_name: "Li Feng"})

      say(
        "Type a name, a login or an email address in the search box. The old rows are searched like any other list here."
      )
    end

    step :read_the_record, as: :admin do
      expect(record: {:li, legacy_state: "suspended", lifecycle_status: :inactive})
      figure(:one_person, frame: {:table, "table"})

      say(
        "The row shows both readings side by side: the old system says suspended, and this application counts that as inactive. This page only reads, so a change is made in the old system."
      )
    end

    step :see_the_old_data_as_it_is, as: :admin do
      search("table", "Kowalczyk")
      expect(record: {:first_dana, email: "Dana@corp.example"})
      expect(record: {:second_dana, email: "dana@corp.example"})
      figure(:two_accounts, frame: {:table, "table"})

      say(
        "Now search for Kowalczyk. Two accounts answer, with email addresses that differ only in a capital letter. The old system allowed it, and you can see it before moving any data."
      )
    end
  end
end
