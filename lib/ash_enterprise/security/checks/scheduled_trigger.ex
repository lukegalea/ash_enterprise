defmodule AshEnterprise.Security.Checks.ScheduledTrigger do
  @moduledoc """
  A grant path for a resource whose `ash_oban` triggers carry no actor: `ash_oban` itself is
  making the call, and the action is one of `actions:`.

  This application's own triggers run as the `oban` system actor, which the platform's bypass
  admits. A package's fragment may fix `actor_persister :none`, and then neither the scheduler's
  read nor the job has anyone the grant union knows. A bypass in the resource's own `policies`
  block does not help: it covers only the policies declared after it, and the union the base
  injects comes before. So the path is added to the union, with `extra_grants:`.

  Name the read the scheduler and the worker make as well as the triggers' actions. The mark is
  `ash_oban`'s private context (`AshOban.Checks.AshObanInteraction`), which no caller's input
  sets.
  """

  use Ash.Policy.SimpleCheck

  alias AshOban.Checks.AshObanInteraction

  @impl true
  def describe(opts), do: "ash_oban is running one of #{inspect(opts[:actions])}"

  @impl true
  def match?(actor, %{action: %{name: name}} = context, opts),
    do: name in opts[:actions] and AshObanInteraction.match?(actor, context, [])

  def match?(_actor, _context, _opts), do: false
end
