defmodule AshEnterprise.Process.DecisionResolver do
  @moduledoc """
  Answers a business rule task by evaluating a published DMN decision.

  The join between the two packages, and the reason they are two: `ash_bpmn` reaches a
  decision only through this behaviour, so the process engine has no dependency on
  `ash_decisions` and a host could implement it over a config file, a feature flag service, or
  nothing at all.

  ## What "latest published" means here, and what it does not

  A business rule task's `binding="latest"` resolves the decision **at the moment the node
  executes**, not when the process was published. That is the right default and it is worth
  being explicit about, because it is the opposite of how process definitions behave: an
  instance pins its process version for life, and its decisions do not.

  The asymmetry is deliberate. A process version is a *shape* — change it under a running
  instance and there may be no node where its token is standing. A decision is a *rule*, and
  the reason a business keeps its rules outside code is precisely so that changing one takes
  effect without redeploying or restarting anything already in flight. A process that must
  freeze a rule can say so with `binding="pinned"` and a version.

  ## The evaluation is evidence

  Every invocation writes an `AshEnterprise.Decisions.Evaluation` row: which decision, which
  version, what it saw, what it answered. That is the record that makes "why did this request
  get escalated" answerable six months later, and it is the thing a hand-written `case` in an
  action cannot produce at all.

  So the row is required (`record: :required`): a decision whose row could not be written
  fails the business rule task, and the process does not route on an answer nobody can
  later show. The node is retried like any other failure.

  The resolver also hands the engine the ids of the rules that matched, which the engine
  writes onto the instance's `:decision_evaluated` event beside the version that decided.
  That event also keeps the decision's inputs and the outputs the task promotes, so they stay
  in the process's history.

  An error is named by its type (`AshEnterprise.Platform.NamedError`).
  """

  @behaviour AshBpmn.DecisionResolver

  require Ash.Query
  require Logger

  alias AshEnterprise.Decisions.Definition
  alias AshEnterprise.Platform.NamedError

  @impl true
  def decide(ref, inputs, ctx) do
    # Not `ctx[:tenant]`: the engine does not reliably supply it, and a decision evaluated
    # against no tenant records evidence the tenant that caused it cannot see.
    tenant = AshEnterprise.Process.EngineContext.tenant(ctx)

    # Through the domain facade rather than looking the definition up here, so a business rule
    # task and a trigger's routing decision resolve the same way -- including honouring a
    # tenant's binding when it has customized the decision.
    case AshEnterprise.Decisions.evaluate(
           ref,
           inputs,
           [tenant: tenant, correlation_id: correlation_id(ctx), record: :required] ++
             decision_opt(ctx) ++ pinned_opt(ref, ctx, tenant)
         ) do
      {:ok, result} ->
        {:ok,
         %{
           outputs: outputs_map(result.outputs, result.decision),
           version: result.definition_version,
           # The engine's own account of which rules matched, from the same pass that produced
           # the answer. The process event carries it so "which rule sent this instance that
           # way" is answerable from the instance's history without joining to the evaluation.
           rule_ids: result.matched_rule_ids
         }}

      {:error, reason} ->
        {:error, named(reason)}
    end
  rescue
    error -> {:error, NamedError.name(error)}
  end

  # An error is named by its type, as a service task's is (`ActionInvoker`). These say which
  # definition or which input is missing, by key, id or declared name.
  @answers [
    :no_published_baseline,
    :no_published_definition,
    :no_platform_organization,
    :definition_not_found,
    :missing_inputs
  ]

  defp named(reason) when is_tuple(reason) and elem(reason, 0) in @answers, do: reason
  defp named(reason), do: NamedError.name(reason)

  # A case that started under a release manifest evaluates the decision version that
  # manifest pinned, whatever the tenant is bound to now (ADR 0058). A case that started
  # under none, or under one that does not pin this decision, resolves it as ever.
  defp pinned_opt(ref, ctx, tenant) do
    with %{release_manifest_id: id} when is_binary(id) <- ctx[:instance],
         {:ok, manifest} <-
           AshEnterprise.Execution.get_release_manifest(id, authorize?: false, tenant: tenant),
         %{"annotations" => %{"id" => pinned}} <-
           AshEnterprise.Execution.Release.Entries.find(manifest.entries, :decision, ref) do
      [pinned: pinned]
    else
      _not_pinned -> []
    end
  end

  # A diagram whose decision key holds several decisions says which one it means with
  # `ash:decision name=`; the engine forwards that here as `:decision_name`, and the document
  # is evaluated as the named decision rather than as its first. Nil when the diagram does not
  # name one, which is the common single-decision case.
  defp decision_opt(ctx) do
    case ctx[:decision_name] do
      nil -> []
      name -> [decision: name]
    end
  end

  @impl true
  def exists?(ref) do
    # Called by the compiler at publish time, so it must answer for the tenant publishing the
    # diagram. Tenancy is not available at that point, so this asks the broadest question the
    # check is meant to answer: is there a published decision anywhere by this key? A tenant
    # publishing a process against a key only another tenant has is caught at execution
    # instead, which is the weaker of the two guarantees and is stated as such.
    Definition
    |> Ash.Query.for_read(:read)
    |> Ash.Query.filter(key == ^ref and status == :published)
    |> Ash.Query.limit(1)
    |> Ash.read!(actor: AshEnterprise.Platform.SystemActor.process(), tenant: nil)
    |> Enum.any?()
  rescue
    e ->
      Logger.warning(
        "decision resolver: exists?(#{inspect(ref)}) failed: #{Exception.message(e)}"
      )

      false
  end

  # A decision table with one output returns a bare value; with several it returns a context.
  #
  # A business rule task promotes *named* signals, so a bare value needs a name — and the right
  # one is the decision's own, which is what the DMN author sees in the modeller and what they
  # will write in the diagram's `ash:signal from=`. Calling it "result" would invent a third
  # vocabulary nobody asked for.
  defp outputs_map(outputs, _decision) when is_map(outputs), do: outputs
  defp outputs_map(outputs, decision), do: %{decision => outputs}

  defp correlation_id(ctx) do
    case Map.get(ctx, :instance) do
      %{correlation_id: id} -> id
      _ -> nil
    end
  end
end
