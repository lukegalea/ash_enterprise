defmodule AshEnterpriseWeb.A2ui.PromotionsUI do
  @moduledoc """
  Promotions (ADR 0102): the slots this host serves, what each one's candidates claim,
  and what the shadow runs measured. Read-only — the cutover acts are a person's
  confirm-gated verbs over ACP (`promote <slot> <sequence>`, `rollback <slot>`,
  `purge <slot>`), which the platform operator alone may run, and the approval a person records on the linked proposal's own page
  (the queue of what waits is `/app/approvals`). The page is the loop's atlas: which
  slot serves which candidate, what is in shadow, what is retired and still warm, and
  each candidate's claim, kind and content hash — the same rows the artifact pages
  list as the `:promotion_candidate` type, with their semantic diff.

  Candidates appear here and on `/app/artifacts`; a slot's detail names the contract
  digest its evidence is keyed to, so a stale candidate is visible as one measured
  under another digest. The seam journal is not listed here: it is the harness's own
  tape, and the first slot that serves one (PR C's `agent.gate`) brings its watch page.

  Served at `/app/promotions`.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Promotion.Slot
    surface_id "promotions"
    title "Promotions"
    record_label "slot"

    context :slot do
      resource AshEnterprise.Promotion.Slot
      picker false
    end

    query :slots do
      sortable [:key, :epoch]
      filters [:key]
      default_sort key: :asc
      page_size 25
      max_page_size 100

      empty_state title: "No slots",
                  message:
                    "A slot appears here once it is opened — a named implementation point that serves one current candidate and changes only by promotion."
    end

    query :candidates do
      sortable [:slot_id, :sequence]
      filters [:slot_id, :kind, :status, :claim]
      default_sort created_on: :desc
      page_size 25
      max_page_size 100

      empty_state title: "No candidates",
                  message:
                    "A candidate appears here when machinery proposes one to a slot: a versioned implementation with a claim and a pre-registered acceptance gate."
    end

    query :shadow_runs do
      sortable [:created_on]
      filters [:slot_id, :candidate_id, :gate, :complete]
      default_sort created_on: :desc
      page_size 25
      max_page_size 100

      empty_state title: "No shadow runs",
                  message:
                    "A shadow run appears here when a candidate is built for shadow: one comparison of the candidate against the recorded seam traffic, keyed to its hash and the contract digest."
    end

    component :table, :slots do
      description "Only the platform operator promotes, rolls back or purges. What a slot served before its last switch stays as Retired until they purge it. The next promotion waits for that purge."

      fields [
        :key,
        :title,
        :epoch,
        :current_candidate_id,
        :shadow_candidate_id,
        :retired_candidate_id,
        :contract_digest
      ]

      read_action :read
      row_actions [:promote, :rollback, :purge_now]
      query :slots
      select_context :slot
    end

    # It ends the way back, so it asks first, as the chat verb does.
    action :purge_now do
      confirm :destructive

      confirmation do
        title "Purge what %{key} served before?"

        body "It is released, and there is no going back to it: after this the slot cannot be rolled back."

        confirm_label "Purge"
      end
    end

    component :table, :candidates do
      fields [:slot_id, :sequence, :kind, :status, :claim, :content_hash, :proposal]
      read_action :read
      query :candidates
      resource AshEnterprise.Promotion.Candidate
    end

    component :table, :shadow_runs do
      fields [
        :slot_id,
        :candidate_id,
        :candidate_hash,
        :contract_digest,
        :mode,
        :gate,
        :complete,
        :counts
      ]

      read_action :read
      query :shadow_runs
      resource AshEnterprise.Promotion.ShadowRun
    end

    component :detail, :slot_detail do
      context :slot
      no_record_text "Choose a slot to see it here."

      fields [
        :key,
        :title,
        :epoch,
        :contract,
        :contract_digest,
        :residual_route,
        :current_candidate_id,
        :shadow_candidate_id,
        :retired_candidate_id,
        :journal,
        :guard,
        :reading,
        :drift_max
      ]
    end

    field :key do
      label "Slot"
    end

    field :epoch do
      label "Epoch"
    end

    field :contract_digest do
      label "Contract"
    end

    field :current_candidate_id do
      label "Current"
    end

    field :shadow_candidate_id do
      label "Shadow"
    end

    field :retired_candidate_id do
      label "Retired"
    end
  end
end
