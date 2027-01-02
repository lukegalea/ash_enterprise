defmodule AshEnterprise.Security.Validations.RoleKeepsItsName do
  @moduledoc """
  Rejects renaming the two roles the platform finds by their name: the tenant's Administrator
  and the Platform Operator.

  Four-eyes approvals that name the Administrator role, and the approval-posture
  rules (`AshEnterprise.Execution.Authority`), find the role by its name.
  Renaming it would let one administrator set the other aside without
  revoking anything: rename the role both hold, create a new "Administrator" and take
  it, and be its only holder. The seeder, and a task nobody else can be offered
  (`AshEnterprise.Process.AssignmentResolver`), find the Platform Operator role the same way.

  The starter roles may be renamed: nothing finds them by name but the seeder, which then
  makes the missing one again.
  """
  use Ash.Resource.Validation

  @names ["Administrator", "Platform Operator"]

  @impl true
  def validate(changeset, _opts, _context) do
    name = changeset.data.name

    if name in @names and Ash.Changeset.get_attribute(changeset, :name) != name,
      do: {:error, error()},
      else: :ok
  end

  @impl true
  def atomic(_changeset, _opts, _context) do
    {:atomic, [:name], expr(name in ^@names and ^atomic_ref(:name) != name),
     expr(
       error(^Ash.Error.Changes.InvalidAttribute, %{
         field: :name,
         value: ^atomic_ref(:name),
         message: ^message()
       })
     )}
  end

  defp error, do: Ash.Error.Changes.InvalidAttribute.exception(field: :name, message: message())

  defp message,
    do:
      "the Administrator and Platform Operator roles keep their names: the platform finds them by name"
end
