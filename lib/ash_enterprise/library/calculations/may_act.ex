defmodule AshEnterprise.Library.Calculations.MayAct do
  @moduledoc """
  Whether to offer the reader an act on a nomination or an offer (`act:`): `:review`, `:offer`
  or `:withdraw`. An expression over the row, and what the reader's context already says of
  their grants, so it reads nothing more. Only whether to show the button: the act checks
  everything again.
  """

  use Ash.Resource.Calculation

  alias AshEnterprise.Library.{Grants, Nomination, Offer}
  alias AshPlatform.Attribution

  @impl true
  def expression([act: act], %{actor: actor}) do
    if Grants.person?(actor) and granted?(act, actor), do: open(act, actor), else: expr(false)
  end

  defp granted?(:review, actor), do: Grants.any?(actor, Nomination, :write)
  defp granted?(:offer, actor), do: Grants.any?(actor, Offer, :create)
  defp granted?(:withdraw, actor), do: Grants.any?(actor, Offer, :write)

  # Not the nominator's to review, whether they act for themselves or for somebody else.
  defp open(:review, actor) do
    people = Enum.reject([actor.id, Attribution.operator_id(actor)], &is_nil/1)

    expr(
      state == :nominated and nominated_by_id not in ^people and
        (is_nil(nominated_on_behalf_by_id) or nominated_on_behalf_by_id not in ^people)
    )
  end

  defp open(:offer, _actor), do: expr(state == :accepted and not exists(offer, true))
  defp open(:withdraw, _actor), do: expr(state == :offered)
end
