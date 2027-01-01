defmodule AshEnterprise.Test.PromotionDecoder do
  @moduledoc """
  A stand-in `AshPromotion.Kind` decoder for the promotion tests: it prepares and
  answers without an instrument, the way a test stands in for the kinds this host
  has not wired a real decoder for yet (`AshPromotion.Kind.for/1`'s gap, filled by
  `candidate.decoder`).
  """

  @behaviour AshPromotion.Kind

  @impl true
  def kind, do: :rule

  @impl true
  def prepare(_candidate, _ctx), do: {:ok, :prepared}

  @impl true
  def evaluate(_prepared, _packet, _ctx), do: {:ok, "routine"}

  @impl true
  def agree?(left, right, _ctx), do: left == right

  @impl true
  def activate(_prepared, _ctx), do: :ok

  @impl true
  def references(_prepared, _ctx), do: 0

  @impl true
  def release(_prepared, _ctx), do: :ok

  @impl true
  def live_shadow?, do: false
end
