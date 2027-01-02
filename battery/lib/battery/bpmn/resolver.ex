defmodule Battery.Bpmn.Resolver do
  @moduledoc """
  The battery's `AshBpmn.AssignmentResolver`.

  The battery's processes have no human tasks; its governed invocations' approvals do
  (`Battery.Execution.RequestApproval`). Two clauses are answered, from the battery's
  own members: a `role` candidate clause names every `Battery.Execution.Member` holding
  that role (an `approver_role` atom matches the role of the same name), a `user`
  clause `"subject.<field>"` names the member in that field of the subject (an agent's
  question goes to the person its run acts for), and an
  exclusion `"subject.<field>"` names the person in that field of the subject. Anything
  else contributes nobody.

  Each candidate carries the clause that named them as its `basis`, and `still_candidate/2`
  asks it again at every act on a task: a role's member still has the role, and a person the
  record names stays named. A row that does not say what named it admits nobody.
  """

  @behaviour AshBpmn.AssignmentResolver

  require Ash.Query

  alias Battery.Execution.Member

  @impl true
  def candidates(specs, ctx), do: {:ok, Enum.flat_map(specs, &candidate(&1, ctx))}

  @impl true
  def exclusions(specs, ctx), do: {:ok, specs |> Enum.flat_map(&excluded(&1, ctx))}

  @impl true
  def still_candidate(%{principal: %{type: :user, id: id}, candidates: candidates}, _ctx) do
    if candidates |> Enum.flat_map(&(&1.basis || [])) |> Enum.any?(&holds?(&1, id)),
      do: :ok,
      else: {:error, "what made them a candidate no longer holds"}
  end

  def still_candidate(_team, _ctx), do: {:error, "the battery has no teams"}

  defp holds?(%{"kind" => "user"}, _id), do: true

  defp holds?(%{"kind" => "role", "of" => role}, id) do
    Member
    |> Ash.Query.filter(id == ^id and role == ^role)
    |> Ash.exists?(authorize?: false)
  end

  defp holds?(_basis, _id), do: false

  defp candidate(%{"kind" => "user", "of" => "subject." <> field}, %{subject: subject})
       when is_map(subject) do
    case Map.get(subject, String.to_existing_atom(field)) do
      nil -> []
      id -> [%{type: :user, id: id, basis: %{"kind" => "user"}}]
    end
  end

  defp candidate(%{"kind" => "role", "of" => role}, _ctx) when is_binary(role) do
    Member
    |> Ash.Query.filter(role == ^role)
    |> Ash.read!(authorize?: false)
    |> Enum.map(&%{type: :user, id: &1.id, basis: %{"kind" => "role", "of" => role}})
  end

  defp candidate(_spec, _ctx), do: []

  defp excluded(%{"who" => "subject." <> field}, %{subject: subject}) when is_map(subject) do
    case Map.get(subject, String.to_existing_atom(field)) do
      nil -> []
      id -> [id]
    end
  end

  defp excluded(_spec, _ctx), do: []
end
