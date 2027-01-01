defmodule AshEnterprise.Mdm.People.SightingSource do
  @moduledoc """
  Where else the people sweep sees people, beside the events and conversations the
  projectors produce (`AshEnterprise.Mdm.People.Adapter`). A host lists its sources:

      config :ash_enterprise, AshEnterprise.Mdm.People,
        sighting_sources: [MyApp.Contacts.PeopleSightings]

  A sighting names a `Canonical.Person` row, the system it was seen in (a string, as
  the projectors' `external_system`), the linked account it came through (or nil), and
  its context:

    * a term shared by the people seen together (as `{:event, id}` is for one calendar
      event): people in one context share context, as attendees of one event do;
    * `:circle`: the person's owner keeps them on a list of their own people (a contact
      list, a plan). A circle sighting counts as shared context with every other person
      of the same owner, which is all the people sweep ever pairs a person with. So a
      contact known only by name, beside a correspondent of the same name, is a
      question for the steward rather than an omitted namesake: same name with shared
      context bands review under the seeded rule set, same name alone bands omit.

  A person with a sighting here is observed even when they have no address, so a
  name-only contact takes part in matching. Sightings of merged people are ignored: their
  rows moved to the golden with the merge.

  Sources are read as the system, once per sweep, and return structural ids only.
  """

  @type sighting :: %{
          required(:person_id) => Ash.UUID.t(),
          required(:system) => String.t(),
          required(:account_id) => Ash.UUID.t() | nil,
          required(:context) => term()
        }

  @doc "The tenant's sightings from this source."
  @callback sightings(tenant :: term()) :: [sighting()]

  @doc "The configured sources' sightings for `tenant`."
  @spec sightings(term()) :: [sighting()]
  def sightings(tenant) do
    :ash_enterprise
    |> Application.get_env(AshEnterprise.Mdm.People, [])
    |> Keyword.get(:sighting_sources, [])
    |> Enum.flat_map(& &1.sightings(tenant))
  end
end
