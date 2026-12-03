defmodule CabWeb.EventsHTML do
  @moduledoc """
  The Spars and Tournaments lists: a search, the filters (club, format,
  status, mine) and one list of `CabWeb.EventRows`.
  """
  use CabWeb, :html

  embed_templates "events_html/*"

  defp statuses,
    do: [
      {"open", gettext("Registration open")},
      {"full", gettext("Registration full")},
      {"closed", gettext("Registration closed")},
      {"running", gettext("Running")},
      {"finished", gettext("Finished")}
    ]

  defp search_label(:spars), do: gettext("Search spars")
  defp search_label(:tournaments), do: gettext("Search tournaments")

  defp empty(:spars, filters) when filters == %{}, do: gettext("No spars yet.")
  defp empty(:tournaments, filters) when filters == %{}, do: gettext("No tournaments yet.")
  defp empty(_kind, _filters), do: gettext("Nothing matches - change the search or the filters.")

  defp filtered(filters), do: for({key, value} <- filters, value, into: %{}, do: {key, value})
end
