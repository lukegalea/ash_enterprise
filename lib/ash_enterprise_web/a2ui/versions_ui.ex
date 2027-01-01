defmodule AshEnterpriseWeb.A2ui.VersionsUI do
  @moduledoc """
  The published versions of every process and decision, which one new cases use, and putting
  another in use (`AshEnterprise.Process.Version`).

  Publishing a version does not switch an organization that follows a platform baseline or has
  chosen a version. This is where somebody does, and the question they answer first says what
  it changes: for running cases, for the recipes whose grant covers only the versions their
  publisher saw, and for a release that named another version.

  The button is offered to those `AshEnterprise.Process.Binding` lets switch. Opened from a row
  of the process or decision catalogue, or from an editor, the page searches for that one's name:
  the search box shows what narrows the list, and emptying it shows the rest.

  Served at `/app/versions`.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Process.Version
    surface_id "versions"
    title "Versions in use"
    record_label "version"

    query :versions do
      search_fields [:key]
      filters [:kind, :state]
      # The read's own order: by kind and key, the newest first.
      sortable [:position]
      default_sort position: :asc
      page_size 25
      max_page_size 100

      empty_state title: "No published versions",
                  message: "A version is listed here once it is published."
    end

    component :table do
      fields [:key, :kind, :version, :source, :state, :published_on]
      query :versions

      # GAP: the version in use has nothing to offer, and its row says "No actions available for
      # this record." (lukegalea/ash_a2ui#385)
      row_actions [:use_version]

      # A newer version that waits to be chosen stands out: publishing it did not switch.
      row_layout do
        title :key
        badge :state
        badge_tones in_use: :success, not_in_use_but_newer: :warning, not_in_use: :neutral
        meta [:kind, :version, :source, :published_on]
        columns 4
      end
    end

    action :use_version do
      label "Use this version"
      visible_when offered?: true
      success_message "New cases of %{key} use %{whose_version}."

      # GAP: effects under a title of the act's own (lukegalea/ash_a2ui#447)
      confirmation do
        title "Use %{whose_version} for %{key}?"
        body "%{what_it_does}"
      end
    end

    field :key do
      label "Name"
    end

    field :kind do
      label "Kind"
    end

    field :version do
      label "Version"
    end

    field :source do
      label "From"
    end

    field :state do
      label "New cases"
    end

    field :published_on do
      label "Published"
    end
  end
end
