defmodule AshEnterprise.Execution.AgentDriftCheck.Failure do
  @moduledoc """
  What a failed step of `AshEnterprise.Execution.AgentDriftCheck` may say in the log:
  the step, the error's class, each error's type and the fields it names, and the actions
  it came through. Never a message or a value, which can hold content. The execution
  sources log a source that failed the same way (`AshEnterprise.ExecutionSources`).

  A column whose stored value cannot be loaded raises an `ArgumentError` that Ash keeps
  only as text, so the exception's name and the attribute's are read from that text, and
  kept only when they are an exception and an attribute this build has.
  """

  @enforce_keys [:step]
  defstruct [:step, :class, errors: [], actions: []]

  @type t :: %__MODULE__{
          step: atom(),
          class: atom(),
          errors: [{String.t(), [atom()]}],
          actions: [String.t()]
        }

  @classes [:forbidden, :invalid, :framework, :unknown]

  # Ash's own words around `inspect(resource).action`.
  @action ~r/\A(?:Error returned from|Exception raised in): ([A-Z][\w.]*\.[a-z_]\w*[?!]?)\z/
  @banner ~r/\A\*\* \(([A-Z][\w.]*)\)/
  @unloadable ~r/ for field :(\w+) in %([A-Z][\w.]*)\{/

  @doc "What may be said about `error`, met at `step`."
  @spec new(atom(), term()) :: t()
  def new(step, error) do
    %__MODULE__{
      step: step,
      class: class(error),
      errors: error |> leaves() |> Enum.map(&{type(&1), fields(&1)}) |> Enum.uniq(),
      actions: actions(error)
    }
  end

  @doc "`failure` as the log says it."
  @spec describe(t()) :: String.t()
  def describe(%__MODULE__{} = failure) do
    errors = Enum.map_join(failure.errors, "; ", &describe_error/1)

    "#{failure.step}: " <>
      if(failure.class, do: "#{failure.class} error, ", else: "") <>
      errors <>
      if(failure.actions == [], do: "", else: ", in " <> Enum.join(failure.actions, " > "))
  end

  defp describe_error({type, []}), do: type
  defp describe_error({type, fields}), do: "#{type} on #{Enum.join(fields, ", ")}"

  defp class(%{class: class}) when class in @classes, do: class
  defp class(_error), do: nil

  # An error class holds the errors that say what went wrong.
  defp leaves(%{errors: [_ | _] = errors}), do: Enum.flat_map(errors, &leaves/1)
  defp leaves(error), do: [error]

  defp type(%{__struct__: module, error: text} = error)
       when is_exception(error) and is_binary(text) do
    case named(@banner, text) do
      [name] -> if exception?(name), do: "#{inspect(module)} (#{name})", else: inspect(module)
      _none -> inspect(module)
    end
  end

  defp type(%{__struct__: module} = error) when is_exception(error), do: inspect(module)
  defp type(_term), do: "an error that is no exception"

  # Atoms only: a name that is still a string is one a caller wrote.
  defp fields(error) when is_exception(error) do
    [Map.get(error, :field) | List.wrap(Map.get(error, :fields))]
    |> Enum.concat(unloadable(error))
    |> Enum.filter(&(is_atom(&1) and not is_nil(&1)))
    |> Enum.uniq()
  end

  defp fields(_term), do: []

  defp unloadable(%{error: text}) when is_binary(text) do
    with [field, name] <- named(@unloadable, text),
         module when not is_nil(module) <- module(name),
         true <- Ash.Resource.Info.resource?(module),
         %{name: field} <- Ash.Resource.Info.attribute(module, field) do
      [field]
    else
      _not_an_attribute -> []
    end
  end

  defp unloadable(_error), do: []

  # Outermost first, as Ash keeps them.
  defp actions(%{bread_crumbs: crumbs}) when is_list(crumbs),
    do: crumbs |> Enum.flat_map(&(named(@action, &1) || [])) |> Enum.uniq()

  defp actions(_error), do: []

  defp named(pattern, text), do: Regex.run(pattern, text, capture: :all_but_first)

  defp exception?(name) do
    module = module(name)
    module != nil and function_exported?(module, :exception, 1)
  end

  defp module(name) do
    module = String.to_existing_atom("Elixir." <> name)
    if Code.ensure_loaded?(module), do: module
  rescue
    ArgumentError -> nil
  end
end
