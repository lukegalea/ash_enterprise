defmodule AshEnterprise.Journeys.Audience do
  @moduledoc """
  Who a guide is for: a reader who can open every surface the journey's main
  persona acts on.

  The main persona is the first the journey declares. The surfaces it acts on are
  those its steps perform a row action on, fill, walk or submit a form on, or open
  or search a table row on (`AshJourneys.Index.references/1`'s `acts_on`, over
  that persona's steps). Steps the other personas take do not count: the leaver
  who opens the launcher and lands on sign in does not make the offboarding guide
  anyone's. A surface is open when its door is (`AshEnterprise.Surfaces.Doors`),
  the same predicate the web and ACP check before they open it.

  A journey whose acted-on surfaces cannot be resolved, or name a page that is not
  a registry surface, admits nobody, and nobody signed in is admitted to any: the
  guide fails closed.

  It is the read grant on `AshEnterprise.Journeys.JourneyGuide`
  (`authorize_if AshEnterprise.Journeys.Audience`), a filter on the guide ids the
  actor is admitted to, and the door of a guide's registry entry
  (`AshEnterprise.Surfaces.open?/2`). Additive: it only ever admits.

  ## Never queries

  The journeys and their references are compiled declarations, and every door
  reads the actor's precomputed `ActorContext`.
  """

  use Ash.Policy.FilterCheck

  require Ash.Expr

  alias AshEnterprise.Surfaces
  alias AshEnterprise.Surfaces.Doors
  alias AshJourneys.{Index, Lock}

  @impl true
  def describe(_opts), do: "the actor can open every surface the guide's main persona acts on"

  @impl true
  def filter(actor, _authorizer, _opts) do
    ids = ids(actor)
    Ash.Expr.expr(id in ^ids)
  end

  @doc "The ids of the configured journeys whose guides `actor` may read."
  @spec ids(term()) :: [String.t()]
  def ids(actor) do
    case Lock.declared() do
      {:ok, declared} -> for {id, journey} <- declared, admits?(journey, actor), do: id
      {:error, _problems} -> []
    end
  end

  @doc """
  Whether `actor` may read the guide of `journey` (a configured journey's id, or a
  declared journey as `AshJourneys.Lock.declared/1` gives it).
  """
  @spec admits?(String.t() | Index.journey(), term()) :: boolean()
  def admits?(_journey, nil), do: false

  def admits?(id, actor) when is_binary(id) do
    with {:ok, declared} <- Lock.declared(),
         {:ok, journey} <- Map.fetch(declared, id) do
      admits?(journey, actor)
    else
      _missing -> false
    end
  end

  def admits?(journey, actor) do
    case acts_on(journey) do
      {:ok, surfaces} -> Enum.all?(surfaces, &(Surfaces.fetch(&1) |> open?(actor)))
      {:error, _problems} -> false
    end
  end

  defp open?(nil, _actor), do: false
  defp open?(surface, actor), do: Doors.open?(surface.door, actor)

  @doc "The surfaces `journey`'s main persona acts on, as registry keys (strings)."
  @spec acts_on(Index.journey()) :: {:ok, [String.t()]} | {:error, [String.t()]}
  def acts_on(%{ir: %{"personas" => [%{"name" => main} | _others]} = ir} = journey) do
    steps = Enum.filter(ir["steps"], &(&1["as"] == main))

    with {:ok, references} <- Index.references(%{journey | ir: %{ir | "steps" => steps}}),
         do: {:ok, references.acts_on}
  end
end
