defmodule AshEnterprise.Accounts.Validations.NoReportingCycle do
  @moduledoc """
  Rejects a reporting chain that loops back on itself: a user's managers, or a
  position's parents.

  A cycle here is worse than an error. `AshPlatform.Security.Hierarchy`'s
  descendant walk would either not terminate or, because it is depth-bounded,
  terminate having computed a *wrong* subordinate set: incorrect authorization
  with no error anywhere.

  Cycles are also possible without anyone doing anything obviously silly: A
  manages B, then a reorganization makes B manage A, and each edit looks
  reasonable on its own.

  Options, all required:

    * `:attribute` — the attribute holding the parent's id. The parent is a
      record of the changeset's own resource.
    * `:self_message` — the refusal when a record names itself.
    * `:cycle_message` — the refusal when the parent is below the record.

  The chain is read in the changeset's tenant. A resource without a tenant
  (`AshEnterprise.Accounts.User`) ignores it.

  The same guard exists for business units in
  `AshEnterprise.Accounts.Changes.MaintainBusinessUnitPath`. There it is
  enforced against the materialized path, here by walking the chain, because
  users and positions have no path column.
  """

  use Ash.Resource.Validation

  require Ash.Query

  # Chains are shallow in practice. This bound exists so a pre-existing cycle
  # in the data cannot make the *validation* hang.
  @max_walk 64

  @impl true
  def init(opts) do
    missing = Enum.reject([:attribute, :self_message, :cycle_message], &opts[&1])
    if missing == [], do: {:ok, opts}, else: {:error, "missing options: #{inspect(missing)}"}
  end

  @impl true
  def validate(changeset, opts, _context) do
    attribute = opts[:attribute]
    id = changeset.data && Map.get(changeset.data, :id)
    parent_id = Ash.Changeset.get_attribute(changeset, attribute)

    cond do
      is_nil(parent_id) ->
        :ok

      # Creating: the new row has no id yet, so it cannot be in its own chain.
      is_nil(id) ->
        :ok

      parent_id == id ->
        invalid(attribute, opts[:self_message])

      id in chain_from(changeset, attribute, parent_id) ->
        invalid(attribute, opts[:cycle_message])

      true ->
        :ok
    end
  end

  # Walk upward from `start_id`, collecting every node in the chain INCLUDING
  # `start_id` and the topmost ancestor.
  #
  # Including the top matters: for `exec` being reparented under `sales`, the
  # chain above `sales` is [sales, exec], and it is `exec` -- the node with no
  # parent -- whose presence proves the cycle. Halting without collecting it
  # silently accepts exactly the cycles this validation exists to reject.
  defp chain_from(changeset, attribute, start_id) do
    Enum.reduce_while(1..@max_walk//1, {[], start_id}, fn _, {acc, current} ->
      case fetch_parent(changeset, attribute, current) do
        nil -> {:halt, {[current | acc], nil}}
        parent_id -> {:cont, {[current | acc], parent_id}}
      end
    end)
    |> elem(0)
  end

  defp fetch_parent(changeset, attribute, id) do
    changeset.resource
    |> Ash.Query.filter(id == ^id)
    |> Ash.Query.select([:id, attribute])
    |> Ash.read_one(authorize?: false, tenant: changeset.tenant)
    |> case do
      {:ok, %{} = record} -> Map.get(record, attribute)
      _ -> nil
    end
  end

  defp invalid(attribute, message) do
    {:error, Ash.Error.Changes.InvalidAttribute.exception(field: attribute, message: message)}
  end
end
