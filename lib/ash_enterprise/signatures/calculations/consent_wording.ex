defmodule AshEnterprise.Signatures.Calculations.ConsentWording do
  @moduledoc """
  The words a person agrees to before they acknowledge, in the locale they read the
  surface in. The same text is shown on every request; what they agree to is recorded as
  the `consented` event, with the time, and the `signed` event records the SHA-256 of what
  they were shown.
  """

  use Ash.Resource.Calculation
  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshEnterprise.Explore.Labels

  @impl true
  def calculate(records, _opts, context) do
    # A surface is read in a task, which has no locale of its own: the reader carries it.
    wording =
      Gettext.with_locale(AshEnterpriseWeb.Gettext, Labels.locale(context.actor), fn ->
        dgettext(
          "default",
          "By choosing \"I agree\" you agree to acknowledge these documents electronically. " <>
            "Acknowledging records that you read this version, with the time and a fingerprint (SHA-256) of the text you were shown."
        )
      end)

    Enum.map(records, fn _signer -> wording end)
  end
end
