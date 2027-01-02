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
    * a run that has not ended and has no step under way (`:queued` or `:waiting`): what a
      `resume`, a `decide :repair` and a `continue` leave;
    * the turn that act has just counted: a turn of theirs (`role` `:user`) at the run's own
      `step_seq`. Any step up to it, in any role, only while a run that continues another
      (`continued_from_id`) is given the conversation it carries, before its first model call.

  A run's `step_seq` is the `seq` of its last step, and a journal holds each `seq` once
  (`unique_seq`). So a step this admits is one the run's row has counted and the journal does
  not have yet; without an act on the run there is none.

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

  defp turn?(changeset, %{status: status} = run) when status in [:queued, :waiting] do
    seq = Ash.Changeset.get_attribute(changeset, :seq)

    (Ash.Changeset.get_attribute(changeset, :role) == :user and seq == run.step_seq) or
      (copying?(run) and seq <= run.step_seq)
  end

  defp turn?(_changeset, _ended_or_running), do: false

  # A continuation its own action has just written: no step of its own yet.
  defp copying?(run),
    do: not is_nil(run.continued_from_id) and run.status == :queued and run.step_count == 0
end
