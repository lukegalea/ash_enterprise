defmodule AshEnterprise.Library.OfferNominated do
  @moduledoc """
  `Nomination.make_offer`: offers the nomination the row names, as the person asking. The right
  is `create` on `AshEnterprise.Library.Offer`, checked there, and a refusal comes back as it is.
  """

  use Ash.Resource.Actions.Implementation

  alias AshEnterprise.Library
  alias AshEnterprise.Security.ActorContext

  @impl true
  def run(input, _opts, %{actor: actor}) do
    case Library.offer(input.arguments.record_id,
           actor: actor,
           tenant: ActorContext.tenant(actor)
         ) do
      {:ok, _offer} -> :ok
      {:error, error} -> {:error, error}
    end
  end
end
