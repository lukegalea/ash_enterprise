defmodule AshEnterprise.Promotion do
  @moduledoc """
  The Promotions bounded context (ADR 0102, Orchestration plane, beside Execution):
  `ash_promotion`'s four fragments — the slot, its candidates, the shadow runs and the
  seam journal — instantiated on the platform base.

  A slot is a named implementation point that serves one current implementation and
  changes only by promotion. Every change moves through the same recorded acts, whatever
  the kind: observe, propose, verify, shadow, cutover, soft-purge, with rollback while
  the retired candidate is unreleased. The acts are the package's; this context declares
  the host's side of them:

    * **The platform operator's acts.** `promote`, `rollback` and `purge_now` are the
      platform operator's (`AshEnterprise.Security.Checks.SlotOperator`): a slot serves
      the whole host, so no tenant's grants reach them. They are `human_only`, and their
      `AshAgent.Effects` declare `approval: :confirm` — over ACP they route as a
      governed invocation the person confirms (`promote <slot> <sequence>`,
      `rollback <slot>`, `purge <slot>`). What a slot served before its last switch is
      kept until `purge_now` releases it; no sweep does.
    * **Machinery's acts.** `build_shadow`, `purge`, `record_reading`,
      `demote_by_guard`, the seam journal's writes and the shadow replays are
      `machinery_only` — the `oban` system actor alone, and no grant row. The
      fragment's scheduled sweeps and shadow-run workers carry no actor at all
      (`actor_persister :none`), so each resource names `ash_oban`'s own interaction
      check in its policies: the slot in the sweeps' own policy
      (`AshEnterprise.Security.Checks.ScheduledTrigger`), the shadow run in a bypass.
    * **The seams.** Proposals (`AshEnterprise.Promotion.Proposals`), the residual
      route (`AshEnterprise.Promotion.Residual`) and the artifact entry
      (`AshEnterprise.Artifacts`, `:promotion_candidate`) bind the package to this
      host's own records. Candidates are the artifact registry's
      `AshEnterprise.Promotion.Differ` type, so they appear on the artifact pages with
      a semantic diff.
  """

  use Ash.Domain, otp_app: :ash_enterprise

  resources do
    resource AshEnterprise.Promotion.Slot
    resource AshEnterprise.Promotion.Candidate
    resource AshEnterprise.Promotion.ShadowRun
    resource AshEnterprise.Promotion.SeamRow
    resource AshEnterprise.Promotion.AttentionEntry
  end
end
