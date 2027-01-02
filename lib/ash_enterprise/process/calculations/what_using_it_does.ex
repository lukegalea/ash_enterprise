defmodule AshEnterprise.Process.Calculations.WhatUsingItDoes do
  @moduledoc """
  What putting a version in use changes, as the sentences a person reads before they confirm
  (`AshEnterprise.Process.Version`), in their language. Nil where it is not offered.

    * What new and running cases do. The two kinds differ: a process instance keeps the version
      it started on, and a decision is resolved when a step runs.
    * That the version is the platform's, when it is.
    * That newer versions stop arriving by themselves, for a key that had no Binding, and what
      still switches it: a person, or a release.
    * The recipes that will run less until a person publishes them again: a standing grant
      covers the definitions its publisher saw and no others, and a human-tasks-only recipe
      runs no step that acts on its own (`AshEnterprise.Process.RecipeAuthority`). Worked out
      with the walk that stamps a grant (`Validations.StandingGrantSteps.definitions/3`).
    * The active releases that name the key. For a process, the choice replaces the release's,
      unless somebody already chose another.
      For a decision, the cases of what the release covers keep the version it pinned. For both,
      a later release replaces the choice, and one that no longer names the key removes the
      Binding (`AshEnterprise.Execution.Release.Bindings`).

  A recipe or a release is named whether or not the reader may open it: they are about to
  change what it does.
  """

  use Ash.Resource.Calculation
  use Gettext, backend: AshEnterpriseWeb.Gettext

  require Ash.Query

  alias AshEnterprise.Bpmn.Subscription
  alias AshEnterprise.Bpmn.Subscription.Authority
  alias AshEnterprise.Bpmn.Subscription.Validations.StandingGrantSteps
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.Release.Entries
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Process.{Resolver, Version}

  @impl true
  def load(_query, _opts, _context), do: [:id, :kind, :definition_id, :key, :source, :offered?]

  @impl true
  def calculate(versions, _opts, %{tenant: tenant}) do
    if Enum.any?(versions, & &1.offered?) do
      known = %{tenant: tenant, recipes: recipes(tenant), releases: releases(tenant)}
      {:ok, Enum.map(versions, &words(&1, known))}
    else
      {:ok, Enum.map(versions, fn _in_use -> nil end)}
    end
  end

  defp words(%{offered?: false}, _known), do: nil

  defp words(version, known) do
    case Resolver.definition(version.kind, version.definition_id, known.tenant) do
      {:ok, definition} -> version |> sentences(definition, known) |> Enum.join(" ")
      {:error, _gone} -> nil
    end
  end

  defp sentences(%{kind: kind} = version, definition, known) do
    ([cases(kind, definition), whose(version), held(version)] ++
       recipe_words(kind, definition, known) ++
       release_words(version, definition, known) ++ later_release(kind, definition, known))
    |> Enum.reject(&is_nil/1)
  end

  defp cases(:decision, %{version: version}) do
    dgettext(
      "default",
      "New cases use version %{version}. Running cases also use it at steps they have not reached, unless a release pinned their version.",
      version: version
    )
  end

  defp cases(:process, %{version: version}) do
    dgettext(
      "default",
      "New cases use version %{version}. Running cases keep their version, but a sub-process they have not reached starts on the chosen version, unless the diagram names another for it.",
      version: version
    )
  end

  defp whose(%{source: :platform}),
    do: dgettext("default", "This is the platform's version, not your organization's own.")

  defp whose(_own), do: nil

  # The id says whether a Binding held the key when the row was read.
  defp held(%{id: id}) do
    unless id =~ Version.held(""),
      do:
        dgettext(
          "default",
          "From now on a newer version is used only when somebody chooses it here or a release puts it in use."
        )
  end

  ## Recipes

  defp recipe_words(:decision, _definition, _known), do: []

  defp recipe_words(:process, chosen, %{recipes: recipes, tenant: tenant}) do
    stopped =
      for recipe <- recipes, stops?(recipe, chosen, tenant), do: recipe.key

    case Enum.sort(stopped) do
      [] ->
        []

      keys ->
        [
          dngettext(
            "default",
            "The recipe %{recipes} was not published for this version: its automatic steps there do not run until a person publishes the recipe again.",
            "The recipes %{recipes} were not published for this version: their automatic steps there do not run until a person publishes each of them again.",
            length(keys),
            recipes: Enum.join(keys, ", ")
          )
        ]
    end
  end

  # Only a recipe that would reach the chosen version, as its process or as a sub-process.
  defp stops?(recipe, chosen, tenant) do
    definitions = StandingGrantSteps.definitions(recipe.process_key, tenant, chosen)

    Enum.any?(definitions, &(&1.id == chosen.id)) and uncovered?(recipe, definitions, chosen)
  end

  defp uncovered?(%{authority: :standing_grant} = recipe, definitions, _chosen),
    do: Enum.any?(definitions, &(&1.id not in (recipe.granted_definition_ids || [])))

  defp uncovered?(%{authority: :human_tasks_only}, _definitions, chosen),
    do: Authority.acting_nodes(chosen.graph) != []

  defp recipes(tenant) do
    Subscription
    |> Ash.Query.for_read(:read, %{}, actor: SystemActor.process(), tenant: tenant)
    |> Ash.Query.filter(
      status == :published and enabled == true and not is_nil(process_key) and
        authority in [:standing_grant, :human_tasks_only]
    )
    |> Ash.read!()
  end

  ## Releases

  defp release_words(%{kind: kind} = row, chosen, %{releases: releases}) do
    for release <- releases,
        %{"annotations" => %{"id" => id, "version" => version}} <-
          [Entries.find(release.entries, kind, chosen.key)],
        id != chosen.id,
        kind == :decision or String.ends_with?(row.id, Version.held(id)),
        do: release_word(kind, release, version)
  end

  defp release_word(:process, release, version) do
    dgettext(
      "default",
      "This replaces version %{version}, which the release %{release} put in use.",
      version: version,
      release: release.key
    )
  end

  defp release_word(:decision, release, version) do
    dgettext(
      "default",
      "The release %{release} pins version %{version}: cases of the processes it covers keep using that one, new cases included, until another release is promoted.",
      version: version,
      release: release.key
    )
  end

  # Only where an active release names the key: what a later one does not name, it leaves alone.
  defp later_release(kind, %{key: key}, %{releases: releases}) do
    if Enum.any?(releases, &Entries.find(&1.entries, kind, key)),
      do: [later_release_word(kind)],
      else: []
  end

  defp later_release_word(:process) do
    dgettext(
      "default",
      "A later release can replace this choice. One that no longer names this process removes it: new cases then use the platform's newest version or, if the platform has none, your organization's own newest."
    )
  end

  defp later_release_word(:decision) do
    dgettext(
      "default",
      "A later release can replace this choice. One that no longer names this decision removes it: new cases then use the platform's newest version, if it has one."
    )
  end

  defp releases(tenant),
    do: Execution.active_release_manifests!(authorize?: false, tenant: tenant)
end
