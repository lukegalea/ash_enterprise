defmodule AshEnterprise.Journeys.World.Acknowledgement do
  @moduledoc """
  A request for one person to acknowledge a policy, bound as their signer row:
  `{:acknowledgement, "dana"}` is the row of `dana@example.com`.

  The administrator publishes the policy and sends the request through the same
  actions, in the same order, as the yearly policy review
  (`AshEnterprise.Signatures.Actions.OpenAcknowledgements`): draft the person's
  acknowledgement, name the policy's document version, add the person as its one
  signer, send it. The review's process and its occurrence are not run here.

  The request itself is bound by `{:acknowledgement_request, "dana"}`
  (`AshEnterprise.Journeys.World.AcknowledgementRequest`). Whichever of the two is
  seeded first opens it; the other finds it.

  The evidence store gives each document version a random id, and the surface
  shows the address it is served at, so the version is ingested first under a
  fixed id. Publishing then finds the same bytes and names that version.
  """

  @behaviour AshEnterprise.Journeys.World.Record

  require Ash.Query

  alias AshEnterprise.Compliance
  alias AshEnterprise.Journeys.World
  alias AshEnterprise.Platform.DemoData
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Signatures
  alias AshEnterprise.Signatures.Request
  alias AshEnterprise.Signatures.Signer

  @policy_key "acceptable-use"
  @title "Acceptable use"
  @version_id "5a1d0c5e-0000-4000-8000-000000000001"

  # Short lines: the words are read in the narrow record beside the list.
  @text """
  SYNTHETIC POLICY
  1. Never share your password.
  2. Lock your screen when away.
  3. Report a lost laptop today.
  """

  @doc "The policy's title, as the world publishes it."
  def title, do: @title

  @doc "The policy's words, as the world publishes them."
  def text, do: @text

  @impl true
  def prepare!(_context), do: :ok

  @impl true
  def seed!(name, %{tenant: tenant} = context) do
    request = ask!(name, context)

    Signer
    |> Ash.Query.filter(request_id == ^request.id)
    |> Ash.read_one!(authorize?: false, tenant: tenant)
  end

  @doc "The request that asks the person `name`, opening it when they have not been asked."
  @spec ask!(String.t(), AshEnterprise.Journeys.World.Record.context()) :: Ash.Resource.record()
  def ask!(name, %{tenant: tenant, admin: admin, root: root}) do
    person = DemoData.ensure_user!(World.email(name), root, tenant, password())
    subject_id = to_string(person.id)
    subject_type = Request.acknowledgement()

    Request
    |> Ash.Query.filter(subject_type == ^subject_type and subject_id == ^subject_id)
    |> Ash.read_one!(authorize?: false, tenant: tenant)
    |> case do
      nil -> open!(person, admin, tenant)
      request -> request
    end
  end

  defp open!(person, admin, tenant) do
    opts = [
      actor: ActorContext.attach(admin, ActorContext.build(admin, tenant: tenant)),
      tenant: tenant
    ]

    ingest!(tenant)
    policy = Compliance.publish_policy!(@policy_key, @title, @text, opts)
    request = Signatures.draft_acknowledgement!(%{user_id: person.id}, opts)

    Signatures.add_signature_document!(
      %{request_id: request.id, source_version_id: policy.document_version_id, position: 1},
      opts
    )

    Signatures.add_signer!(
      %{request_id: request.id, role: :acknowledger, order: 1, user_id: person.id},
      opts
    )

    Signatures.send_signature_request!(request, opts)
  end

  defp ingest!(tenant) do
    sha256 = Base.encode16(:crypto.hash(:sha256, @text), case: :lower)

    AshEvidence.DocumentVersion
    |> Ash.Changeset.for_create(:ingest, %{kind: "policy", bytes: @text, sha256: sha256},
      tenant: tenant,
      authorize?: false
    )
    |> Ash.Changeset.force_change_attribute(:id, @version_id)
    |> Ash.create!()
  end

  defp password, do: Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)
end
