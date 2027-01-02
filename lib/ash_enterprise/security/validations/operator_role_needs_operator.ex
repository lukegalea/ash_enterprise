defmodule AshEnterprise.Security.Validations.OperatorRoleNeedsOperator do
  @moduledoc """
  Only the platform operator assigns a role with operator-only privileges
  (`AshEnterprise.Security.Privilege.operator_only?/1`).

  The privilege side is `AshPlatform.Security.Validations.OperatorPrivilegeNeedsSystemActor`:
  who puts such a privilege on a role. This is the same rule for who hands such a role on.
  `as:` says what the write hands on:

    * `:role` — the role it assigns, to a person, a team or an automation principal, or the
      role of the assignment whose end it moves. An earlier end is anyone's who may write the
      assignment: it takes away.
    * `:membership` and `:team` — the roles the team holds in force, which the person added to
      it, or its members once it is restored, hold through it.

  ## Who may

    * The platform operator (`c:AshAgent.Approval.Authority.operator?/1`), acting as
      themselves, on top of the grant the write itself needs.
    * The system actors that set a deployment up or rebuild it: `seed`, which is who
      `mix ash_enterprise.platform.grant_operator` runs as, `migration` and `replay`. The
      others carry out what a person asked for, as the process engine does when an access
      request is approved, so the rule holds for them, with authorization off too.
    * Trusted server code that turned authorization off, as on the privilege side.

  Removing an assignment is not looked at here.

  ## When

  As the request is made, so that a form and a governed request are refused at once. The
  writes that hand a role on ask again in their own transaction, under the tenant's audit
  lock (`locked?: true`, with `before_action?: true`): the command that grants a role its
  operator-only privileges holds that lock while it checks who has the role, so one of the
  two sees what the other wrote.

  ## Why it is not a policy

  The grants say who may write assignments, and they only add. This is about what the write
  says. It reads the roles, which a validation on a write may do and a policy check may not.
  """

  use Ash.Resource.Validation
  use Gettext, backend: AshEnterpriseWeb.Gettext

  require Ash.Query

  alias AshEnterprise.Audit.LockOrder
  alias AshEnterprise.Execution.Authority
  alias AshEnterprise.Security.Changes.StampValidUntilExtension
  alias AshEnterprise.Security.{Privilege, RolePrivilege, TeamRole}
  alias AshPlatform.SystemActor

  @fields %{role: :role_id, membership: :team_id, team: :id}
  @set_up [:seed, :migration, :replay]

  @impl true
  def init(opts) do
    if is_map_key(@fields, opts[:as]),
      do: {:ok, opts},
      else: {:error, "as must be one of #{inspect(Map.keys(@fields))}"}
  end

  @impl true
  def validate(changeset, opts, context) do
    if opts[:locked?], do: :ok = LockOrder.audit_lock!(changeset.tenant)

    if may?(context) or not reserved?(opts[:as], changeset),
      do: :ok,
      else: {:error, field: @fields[opts[:as]], message: message(opts[:as])}
  end

  defp may?(%{actor: %SystemActor{name: name} = actor}),
    do: name in @set_up and SystemActor.privileged?(actor)

  defp may?(%{authorize?: false}), do: true
  defp may?(%{actor: nil}), do: false
  defp may?(%{actor: actor}), do: Authority.operator?(actor)

  defp reserved?(:role, %{action_type: :update} = changeset) do
    after_change = Ash.Changeset.get_attribute(changeset, :valid_until)

    StampValidUntilExtension.extended?(changeset.data.valid_until, after_change) and
      operator_only?([changeset.data.role_id], changeset.tenant)
  end

  defp reserved?(:role, changeset),
    do: operator_only?([Ash.Changeset.get_attribute(changeset, :role_id)], changeset.tenant)

  defp reserved?(:membership, changeset) do
    changeset
    |> Ash.Changeset.get_attribute(:team_id)
    |> team_roles(changeset.tenant)
    |> operator_only?(changeset.tenant)
  end

  defp reserved?(:team, changeset),
    do: changeset.data.id |> team_roles(changeset.tenant) |> operator_only?(changeset.tenant)

  # The roles the team holds in force, as `AshEnterprise.Security.ActorContext` counts them.
  defp team_roles(nil, _tenant), do: []

  defp team_roles(team_id, tenant) do
    TeamRole
    |> Ash.Query.filter(
      team_id == ^team_id and (is_nil(valid_until) or valid_until > ^DateTime.utc_now())
    )
    |> Ash.Query.select([:role_id])
    |> Ash.read!(authorize?: false, tenant: tenant)
    |> Enum.map(& &1.role_id)
  end

  defp operator_only?(role_ids, tenant) do
    role_ids = Enum.reject(role_ids, &is_nil/1)

    role_ids != [] and
      RolePrivilege
      |> Ash.Query.filter(role_id in ^role_ids)
      |> Ash.Query.load(privilege: [:resource_name])
      |> Ash.read!(authorize?: false, tenant: tenant)
      |> Enum.any?(&Privilege.operator_only?(&1.privilege.resource_name))
  end

  defp message(:team) do
    dgettext_noop(
      "errors",
      "only the platform operator restores a team that holds a role with operator-only privileges"
    )
  end

  defp message(:membership) do
    dgettext_noop(
      "errors",
      "only the platform operator adds someone to a team that holds a role with operator-only privileges"
    )
  end

  defp message(:role) do
    dgettext_noop(
      "errors",
      "only the platform operator assigns a role with operator-only privileges"
    )
  end
end
