defmodule AshEnterpriseWeb.A2ui.LibraryUI do
  @moduledoc """
  The Library (ADR 0100): the exact versions on offer in this organization, when to use each
  and when not (`AshEnterprise.Library.Offer`). A withdrawn offer leaves the list, is under its
  own view, and still opens with who withdrew it, when and why.

  **Withdraw** ends an offer with a reason. It is offered to people who hold the right, and
  the action checks it again. Nothing here runs or installs a version: the notice on an offer
  says whether the reader may read it, and links to its page when they may.

  Served at `/app/library`. Versions are put forward at `/app/library/nominate` and reviewed at
  `/app/library/nominations`.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Library.Offer
    surface_id "library"
    title "Library"
    record_label "offer"

    context :offer do
      resource AshEnterprise.Library.Offer
      record_name :key
      picker false
    end

    # A view is labelled by its preset's name, so the name is the word for a person.
    query :offers do
      search_fields [:key]
      sortable [:key, :offered_at]
      default_sort offered_at: :desc
      page_size 25
      default_preset :available

      empty_state title: "Nothing is on offer",
                  message: "A version is offered after a second person has reviewed it."

      preset :available do
        read_action :available
      end

      preset :withdrawn do
        filter state: :withdrawn

        empty_state title: "Nothing was withdrawn",
                    message: "An offer somebody withdraws is listed here."
      end
    end

    component :table do
      display :compact
      fields [:key, :state, :version, :purpose, :offered_at]
      read_action :read
      query :offers
      select_context :offer
      row_actions [:withdraw]

      row_layout do
        title :key
        badge :state
        badge_text offered: "On offer", withdrawn: "Withdrawn"
        badge_tones offered: :success, withdrawn: :warning
        meta [:version, :purpose, :offered_at]
        columns 2
      end
    end

    component :detail, :access do
      context :offer
      lead true
      visible :access_known

      alert do
        variant :info
        title "Using this version"
        message :access_note
        link_href :version_href
        link_label :version_link_label
      end
    end

    component :detail, :offer_detail do
      context :offer
      no_record_text "Choose an offer to see it here."

      fields [
        :key,
        :version,
        :state,
        :withdrawal_reason,
        :withdrawn_by,
        :withdrawn_at,
        :purpose,
        :negative_case,
        :positive_case,
        :review_note,
        :uses,
        :nominated_by,
        :reviewed_by,
        :offered_by,
        :offered_at,
        :content_hash
      ]

      hide_empty [:withdrawal_reason, :withdrawn_by, :withdrawn_at]
    end

    layout :directory do
      column :list, weight: 5, components: [:table], contexts: [:offer], label: "List"

      column :record,
        weight: 3,
        min: 320,
        expanded: true,
        components: [:offer_detail],
        label: "This offer"
    end

    action :withdraw do
      label "Withdraw"
      tone :danger
      visible_when withdrawable: true
      prompt_fields [:withdrawal_reason]
      prompt_title "Withdraw: new use stops, and work that already uses the version goes on"
    end

    field :key do
      label "Decision"
    end

    field :version do
      label "Version"
    end

    field :state do
      label "Status"
      badge_text offered: "On offer", withdrawn: "Withdrawn"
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

    field :review_note do
      label "What the reviewer said"
    end

    field :uses do
      label "What it uses"
      empty_text "Nothing else"
    end

    field :nominated_by do
      label "Nominated by"
    end

    field :reviewed_by do
      label "Reviewed by"
    end

    field :offered_by do
      label "Offered by"
    end

    field :offered_at do
      label "Offered"
    end

    field :withdrawn_by do
      label "Withdrawn by"
    end

    field :withdrawn_at do
      label "Withdrawn on"
    end

    field :withdrawal_reason do
      label "Why it was withdrawn"
    end

    field :content_hash do
      label "Content hash"
    end
  end
end
