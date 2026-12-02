defmodule AshEnterprise.Studio.Adapters do
  @moduledoc """
  Which `ash_studio` adapter drafts each artifact type here, and through what.

  | Type | Adapter | Drafts into |
  |---|---|---|
  | `:surface` | `AshStudio.Adapters.Surface` | the artifact row; publishes to `AshEnterprise.Studio.PublishedSurface` |
  | `:decision` | `AshStudio.Adapters.Decision` | `AshEnterprise.Decisions.Definition` |
  | `:process` | `AshStudio.Adapters.Process` | `AshEnterprise.Bpmn.Definition` |

  `:agent_version` has no adapter in C1 (C1 design §5.1, default 5): its publish is a
  four-eyes act of its own and its tests are fixture-only.

  ## Surfaces

  A studio surface may name the composer's resources and the dynamic allowlist
  (`allowlist/0`, design §5.1 default 3) and nothing else, and it is read-only: no
  form, row or bulk action, inline edit, report or prompt
  (`AshEnterprise.Assistant.Composer.read_only/1`, default 4).
  """

  alias AshEnterprise.Assistant.Composer

  @doc "The adapter for `type` and its options, or `{:error, reason}` for a type C1 does not draft."
  @spec for_type(atom()) :: {:ok, {module(), keyword()}} | {:error, String.t()}
  def for_type(:surface),
    do:
      {:ok,
       {AshStudio.Adapters.Surface,
        resource: AshEnterprise.Studio.PublishedSurface,
        allowlist: allowlist(),
        approve: &Composer.read_only/1}}

  def for_type(:decision),
    do: {:ok, {AshStudio.Adapters.Decision, resource: AshEnterprise.Decisions.Definition}}

  def for_type(:process),
    do: {:ok, {AshStudio.Adapters.Process, resource: AshEnterprise.Bpmn.Definition}}

  def for_type(:agent_version),
    do: {:error, "agent versions are not drafted in the studio yet"}

  def for_type(type), do: {:error, "no artifact type #{inspect(type)}"}

  @doc """
  The resources a studio surface may name: the composer's (`Composer.allowlist/0`) and
  `AshEnterprise.Surfaces.dynamic_allowlist/0`. Configuration, never input.
  """
  @spec allowlist() :: %{String.t() => module()}
  def allowlist,
    do: Map.merge(Composer.allowlist(), AshEnterprise.Surfaces.dynamic_allowlist())
end
