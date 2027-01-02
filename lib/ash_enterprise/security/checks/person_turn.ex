defmodule AshEnterprise.Security.Checks.PersonTurn do
  @moduledoc """
  Whether an `append` to a run's journal (`AshEnterprise.Execution.Step`) is a person's words,
  written by their own act on the run: the note of a `resume` or of a `decide :repair`, and the
  conversation a `continue` copies with its note.

  `append` is `machinery_only`, so no role reaches it, and the run's own actions write these
  steps as the person who acted. The package hands the run over in the changeset's context
  (`AshAgent.Run.Changes.RecordStep`), after that act was authorized and recorded. This admits:

    * a person, never a system actor or an automation principal;
    * a step of the run handed over, and of no other;
    * a turn of theirs (`role` `:user`); any other role only while a run that continues another
      (`continued_from_id`) is given the conversation it carries.

  The context is private: no API and no form sets it. That is what an engine bypass rests on
  too (`AshPlatform.Security.Policies`).

  ## Never queries

  Everything is on the changeset and on the actor's `AshEnterprise.Security.ActorContext`.
  """

  use Ash.Policy.SimpleCheck

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Execution.Run
  alias AshEnterprise.Platform.AutomationPrincipal
  alias AshEnterprise.Security.ActorContext

  @impl true
  def describe(_opts), do: "a person's own act on the run writes their turn in its journal"

  @impl true
  def match?(%User{} = actor, %{subject: %Ash.Changeset{} = changeset}, _opts) do
    run_id = Ash.Changeset.get_attribute(changeset, :run_id)

    case changeset.context do
      %{ash_agent: %{run: %Run{id: ^run_id} = run}} -> person?(actor) and turn?(changeset, run)
      _not_an_act_on_this_run -> false
    end
  end

  def match?(_actor, _context, _opts), do: false

  defp person?(actor) do
    context = ActorContext.for_actor(actor)

    not context.system? and not is_nil(context.user_id) and
      is_nil(AutomationPrincipal.requested(actor))
  end

  defp turn?(changeset, run) do
    Ash.Changeset.get_attribute(changeset, :role) == :user or not is_nil(run.continued_from_id)
  end
end
