defmodule AshEnterpriseWeb.A2ui.LibraryNominationsUI do
  @moduledoc """
  The versions put forward for the Library (ADR 0100), waiting for a review first
  (`AshEnterprise.Library.Nomination`).

    * **Review** accepts or declines one, with a note. It is not offered to the person who
      nominated it, and the action refuses them.
    * **Offer** recommends an accepted version to the organization
      (`AshEnterprise.Library.Nomination.make_offer`). The nominator may do it: a second person
      has already accepted it.

  Both run as the clicking person, who must hold the right to each. The version is looked up
  again each time, and one that changed is refused.

  Served at `/app/library/nominations`.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Library.Nomination
    surface_id "library_nominations"
    title "Library nominations"
    record_label "nomination"

    context :nomination do
      resource AshEnterprise.Library.Nomination
      record_name :key
      picker false
    end

    query :nominations do
      search_fields [:key]
      sortable [:key, :created_on]
      default_sort created_on: :desc
      page_size 25
      default_preset :waiting

      empty_state title: "No nomination waits",
                  message: "A version somebody puts forward is listed here."

      preset :waiting do
        filter state: :nominated
      end

      preset :accepted do
        filter state: :accepted
      end

      preset :declined do
        filter state: :declined
      end
    end

    component :table do
      display :compact
      # Few columns, so that Review and Offer are in view beside the record: the rest is there.
      fields [:key, :state, :version, :created_on]
      read_action :read
      query :nominations
      select_context :nomination
      row_actions [:review, :make_offer]

      row_layout do
        title :key
        badge :state
        badge_text nominated: "Waiting for review", accepted: "Accepted", declined: "Declined"
        badge_tones nominated: :info, accepted: :success, declined: :warning
        meta [:version, :created_on]
        columns 2
      end
    end

    component :detail, :nomination_detail do
      context :nomination
      no_record_text "Choose a nomination to see it here."

      fields [
        :key,
        :version,
        :state,
        :purpose,
        :negative_case,
        :positive_case,
        :nominated_by,
        :created_on,
        :review_note,
        :reviewed_by,
        :reviewed_at,
        :content_hash
      ]

      hide_empty [:review_note, :reviewed_by, :reviewed_at]
    end

    layout :directory do
      column :list, weight: 5, components: [:table], contexts: [:nomination], label: "List"

      column :record,
        weight: 3,
        min: 320,
        expanded: true,
        components: [:nomination_detail],
        label: "Nomination"
    end

    action :review do
      label "Review"
      visible_when reviewable: true
      prompt_fields [:outcome, :review_note]
      prompt_title "Review: is it right for what it says it is for?"
    end

    action :make_offer do
      label "Offer"
      visible_when offerable: true
    end

    field :key do
      label "Decision"
    end

    field :version do
      label "Version"
    end

    field :state do
      label "Status"
      badge_text nominated: "Waiting for review", accepted: "Accepted", declined: "Declined"
    end

    field :purpose do
      label "When to use it"
    end

    field :negative_case do
      label "When not to use it"
    end

    field :positive_case do
      label "Test that shows it working"
    end

    field :nominated_by do
      label "Nominated by"
    end

    field :created_on do
      label "Nominated"
    end

    field :review_note do
      # Asked of the reviewer and read by everybody after, under the one label.
      label "What was checked"
    end

    field :reviewed_by do
      label "Reviewed by"
    end

    field :reviewed_at do
      label "Reviewed"
    end

    field :content_hash do
      label "Content hash"
    end

    argument :outcome do
      label "Your answer"
    end
  end
end
