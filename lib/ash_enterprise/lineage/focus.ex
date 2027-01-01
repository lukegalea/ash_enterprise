defmodule AshEnterprise.Lineage.Focus do
  @moduledoc """
  What a lineage walk starts from, as a record a page's context can select: a
  run (`run:<uuid>`), a job (`job:<uuid>`) or a dataset
  (`dataset:<namespace>/<name>`), the keys `AshEnterprise.Lineage.GraphSource`
  gives its nodes.

  Nothing is stored and nothing is read: a key that parses comes back as it is,
  whether anything is kept for it or not. The walk (`AshEnterprise.Lineage.Query`)
  answers that, as the reader. Asked for no key in particular, or for one that
  does not parse, it has no records. Readable by anyone who can open the page; it
  holds no data.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Lineage,
    data_layer: Ash.DataLayer.Simple,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    audit?: false,
    lineage?: false,
    policies?: false

  alias AshEnterprise.Lineage.Query

  @uuid "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
  @run ~r/\Arun:(#{@uuid})\z/
  @job ~r/\Ajob:(#{@uuid})\z/
  @dataset ~r/\Adataset:([^\/\s]{1,255})\/(\S{1,255})\z/u

  attributes do
    attribute :id, :string do
      primary_key? true
      allow_nil? false
      public? true
      constraints trim?: false
      description "The key: `run:<uuid>`, `job:<uuid>` or `dataset:<namespace>/<name>`."
    end
  end

  actions do
    read :read do
      primary? true
      manual AshEnterprise.Lineage.Focus.Read
    end
  end

  policies do
    policy action_type(:read) do
      authorize_if always()
    end
  end

  @doc "What a key names, or nil for one that names nothing."
  @spec parse(String.t() | nil) :: Query.focus() | nil
  def parse(key) when is_binary(key) do
    cond do
      match = Regex.run(@run, key, capture: :all_but_first) ->
        {:run, hd(match)}

      match = Regex.run(@job, key, capture: :all_but_first) ->
        {:job, hd(match)}

      match = Regex.run(@dataset, key, capture: :all_but_first) ->
        List.to_tuple([:dataset | match])

      true ->
        nil
    end
  end

  def parse(_no_key), do: nil

  @type t :: %__MODULE__{}
end
