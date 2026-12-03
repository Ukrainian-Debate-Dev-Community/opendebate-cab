defmodule CabWeb.EventsHTML do
  @moduledoc """
  The Spars and Tournaments lists: the public site's filters (a search
  and a club as GET forms, status, format and mine as link pills) over
  one list of `CabWeb.EventRows`.
  """
  use CabWeb, :html

  embed_templates "events_html/*"

  defp path(:spars), do: ~p"/spars"
  defp path(:tournaments), do: ~p"/tournaments"

  defp statuses,
    do: [
      {"open", gettext("Registration open")},
      {"full", gettext("Registration full")},
      {"closed", gettext("Registration closed")},
      {"running", gettext("Running")},
      {"finished", gettext("Finished")}
    ]

  defp formats, do: for(key <- Cab.Format.keys(), do: {key, format_name(key)})

  # a GET form keeps the other filters as hidden fields
  defp others(filters, name),
    do: for({key, value} <- filters, key != name, value not in [nil, ""], do: {key, value})

  defp empty(:spars, filters) when filters == %{}, do: gettext("No spars yet.")
  defp empty(:tournaments, filters) when filters == %{}, do: gettext("No tournaments yet.")
  defp empty(_kind, _filters), do: gettext("Nothing matches these filters.")

  defp set(filters), do: for({key, value} <- filters, value, into: %{}, do: {key, value})
end
