defmodule AshEnterprise.Provenance.Calculations.WhyLink do
  @moduledoc """
  A link from a record's field to the Why page's answer for it (ADR 0078): the
  page (`/app/why`) opened on the field's address, already answered
  (`?report[why][address]=<address>`, ash_a2ui's report deep link).

      calculate :name_why_url, :string, {WhyLink, field: :name}
      calculate :name_why, :string, {WhyLink, field: :name, text: "Where it came from"}

  With `:text` the value is that text (a link field's own value), in the
  reader's locale from the provenance catalog (mark it there with
  `dgettext_noop`), without it the URL (the field its `link_url` names). Both are `nil`, so the link is not
  offered, unless the reader has the steward's Why turned on
  (`ont_steward_why`) and the Why page open (`ont_why`). A flag offers a link
  and authorizes nothing: the page answers as the reader, through the policies
  of every record it reads. The check reads the reader's precomputed context
  and never queries (`AshEnterprise.Flags.enabled?/2`).
  """

  use Ash.Resource.Calculation

  alias AshEnterprise.Flags
  alias AshEnterprise.Provenance
  alias AshEnterprise.Provenance.Registry
  alias AshProvenance.Address

  @flags ["ont_why", "ont_steward_why"]

  @impl true
  def init(opts) do
    if is_atom(opts[:field]) and not is_nil(opts[:field]) and
         (is_nil(opts[:text]) or is_binary(opts[:text])),
       do: {:ok, opts},
       else: {:error, "field is required, and text is a string when given"}
  end

  @impl true
  def load(_query, _opts, _context), do: []

  @impl true
  def calculate([], _opts, _context), do: {:ok, []}

  def calculate([%resource{} | _] = records, opts, context) do
    with true <- Enum.all?(@flags, &Flags.enabled?(context.actor, &1)),
         {:ok, type} <- Registry.token(resource) do
      {:ok, Enum.map(records, &value(&1, type, opts))}
    else
      _off_or_unaddressable -> {:ok, Enum.map(records, fn _record -> nil end)}
    end
  end

  # The text in the reader's locale: a resource marks it for the provenance
  # catalog with `dgettext_noop`, and it is translated here, where it is shown.
  defp value(record, type, opts) do
    if is_binary(opts[:text]),
      do: Gettext.dgettext(AshEnterpriseWeb.Gettext, "provenance", opts[:text]),
      else: url(record, type, opts[:field])
  end

  defp url(record, type, field) do
    address =
      Address.new!(
        base: Provenance.base(),
        type: type,
        id: to_string(record.id),
        attribute: Atom.to_string(field)
      )

    "/app/why?" <>
      Plug.Conn.Query.encode(%{"report" => %{"why" => %{"address" => Address.to_iri(address)}}})
  end
end
