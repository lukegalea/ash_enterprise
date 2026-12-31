defmodule AshEnterpriseWeb.A2ui.LibraryNominateUI do
  @moduledoc """
  Putting a version forward for the Library (ADR 0100): the published versions the reader may
  read of each type that can be offered, with **Nominate** beside each, and the types that
  cannot be offered yet, each with its reason (`AshEnterprise.Library.Candidate`).

  Nominate asks when to use the version, which test shows it working and when it must not be
  used. The exact version and its content hash are the row's, never typed.

  Served at `/app/library/nominate`.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Library.Candidate
    surface_id "library_nominate"
    title "Nominate a version"
    record_label "version"
    component_order :declared

    query :versions do
      search_fields [:key]
      sortable [:key, :published_at]
      default_sort published_at: :desc
      page_size 25

      empty_state title: "No version can be nominated",
                  message:
                    "The published decisions and agent versions you may read are listed here."
    end

    component :table, :versions do
      heading "Versions you can put forward"

      description "The newest published decisions and agent versions you may read. Somebody else reviews what you nominate."

      fields [:key, :type_label, :version, :published_at, :content_hash]
      read_action :read
      query :versions
      row_actions [:nominate]

      row_layout do
        title :key
        meta [:type_label, :version, :published_at, :content_hash]
        columns 2
      end
    end

    component :table, :not_offered do
      heading "What cannot be offered yet"
      fields [:type_label, :why_not]
      read_action :not_offered

      row_layout do
        title :type_label
        meta [:why_not]
        columns 1
      end
    end

    action :nominate do
      label "Nominate"
      visible_when nominatable: true
      prompt_fields [:purpose, :positive_case, :negative_case]
      prompt_title "Nominate this version"
      refreshes [:versions]
    end

    field :key do
      label "Name"
    end

    field :type_label do
      label "Type"
    end

    field :version do
      label "Version"
    end

    field :published_at do
      label "Published"
    end

    field :content_hash do
      label "Content hash"
    end

    field :why_not do
      label "Why not"
    end

    argument :purpose do
      label "When to use it"
    end

    argument :positive_case do
      label "Test that shows it working"
      help "The committed test, by file or name."
    end

    argument :negative_case do
      label "When it must not be used"
    end
  end
end
