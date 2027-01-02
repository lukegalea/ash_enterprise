defmodule AshEnterprise.Test.PromotionSlots do
  @moduledoc """
  SYNTHETIC promotion slots: one that has been switched once, so it serves a current
  candidate at epoch 1 and holds the one it served before as retired.
  """

  alias AshEnterprise.Promotion.{Candidate, Slot}

  @doc "`%{slot:, current:, retired:}`. Drops the slot's cached pointer when the test ends."
  def switched!(attrs \\ %{}) do
    slot =
      Ash.create!(
        Slot,
        Map.merge(
          %{
            key: "switched.slot.#{System.unique_integer([:positive])}",
            contract: %{"input" => %{}, "output" => "string"}
          },
          attrs
        ),
        action: :open,
        authorize?: false
      )

    ExUnit.Callbacks.on_exit(fn -> AshPromotion.Pointer.drop(slot.key) end)

    retired = candidate!(slot, :retired)
    current = candidate!(slot, :active)

    slot =
      Ash.Seed.update!(slot, %{
        epoch: 1,
        current_candidate_id: current.id,
        retired_candidate_id: retired.id
      })

    %{slot: slot, retired: retired, current: current}
  end

  def reload(slot), do: Ash.get!(Slot, slot.id, authorize?: false)

  defp candidate!(slot, status) do
    Candidate
    |> Ash.create!(
      %{
        slot_id: slot.id,
        kind: :rule,
        artifact: %{
          "type" => "rule_set",
          "key" => slot.key,
          "version" => 1,
          "content_hash" => "SYNTHETIC: #{status}",
          "locator" => %{}
        },
        claim: :equivalent,
        decoder: AshEnterprise.Test.PromotionDecoder,
        proposal: %{"resource" => "SYNTHETIC", "id" => Ash.UUID.generate()}
      },
      action: :propose,
      authorize?: false
    )
    |> Ash.Seed.update!(%{status: status})
  end
end
