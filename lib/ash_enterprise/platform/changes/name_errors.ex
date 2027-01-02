defmodule AshEnterprise.Platform.Changes.NameErrors do
  @moduledoc """
  Names the errors of an action when a trigger of its resource runs it
  (`AshEnterprise.Platform.NamedError`). Anybody else who calls the action gets the error in
  full. A resource with a trigger puts it on its writes:

      changes do
        change AshEnterprise.Platform.Changes.NameErrors, on: [:create, :update, :destroy]
      end

  The resources of `ash_agent` bring their own (`AshAgent.Sealed.NameErrors`).
  """

  use Ash.Resource.Change

  alias AshEnterprise.Platform.NamedError

  @impl true
  def change(changeset, _opts, _context) do
    if NamedError.for_trigger?(changeset) do
      # An error found while the changeset is built ends the action before any hook runs.
      %{changeset | errors: Enum.map(changeset.errors, &NamedError.for_job/1)}
      |> Ash.Changeset.handle_errors(handler(changeset.handle_errors))
      |> Ash.Changeset.around_transaction(&run/2)
    else
      changeset
    end
  end

  defp run(changeset, callback), do: NamedError.reported(fn -> callback.(changeset) end)

  # An action that must be atomic has no hook to run, so its errors stay as they are.
  @impl true
  def atomic(%{action: action} = changeset, _opts, _context) do
    if NamedError.for_trigger?(changeset) and not Map.get(action, :require_atomic?, false),
      do: {:not_atomic, "its errors are named"},
      else: :ok
  end

  defp handler(nil), do: fn _changeset, error -> NamedError.for_job(error) end

  # The action's own `error_handler` comes first.
  defp handler(own) do
    fn changeset, error ->
      case own.(changeset, error) do
        %Ash.Changeset{} = changeset -> changeset
        {%Ash.Changeset{} = changeset, error} -> {changeset, NamedError.for_job(error)}
        error -> NamedError.for_job(error)
      end
    end
  end
end
