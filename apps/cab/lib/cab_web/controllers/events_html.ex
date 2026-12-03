defmodule CabWeb.EventsHTML do
  @moduledoc """
  The Spars and Tournaments lists: the filters (club, format, mine) and
  the sections Live now, Coming up, Past, each `CabWeb.EventRows`.
  """
  use CabWeb, :html

  embed_templates "events_html/*"

  defp nouns(:spars), do: gettext("spars")
  defp nouns(:tournaments), do: gettext("tournaments")

  defp running_empty(:spars), do: gettext("No spar is running.")
  defp running_empty(:tournaments), do: gettext("No tournament is running.")

  defp coming_empty(:spars), do: gettext("No spars coming up.")
  defp coming_empty(:tournaments), do: gettext("No tournaments coming up.")

  defp past_empty(:spars), do: gettext("No finished spars yet.")
  defp past_empty(:tournaments), do: gettext("No finished tournaments yet.")
end
