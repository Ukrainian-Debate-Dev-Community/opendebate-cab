defmodule CabWeb.HomeHTML do
  @moduledoc """
  The home page: Now, invitations, Open events (all, the rated or the
  unrated) with the person's part in each; a welcome for visitors.
  """
  use CabWeb, :html

  embed_templates "home_html/*"

  @doc "The home page's dot: owed as Now says (a head's work too), news from the seats."
  def tab_dot(seats, inbox),
    do: %{CabWeb.SeatHTML.tab_dot(seats) | due: Enum.any?(inbox, & &1.due)}

  # Open events' filter, and where its whole list is
  defp shows,
    do: [
      {"rated", gettext("Rated")},
      {"unrated", gettext("Not rated")}
    ]

  defp open_empty("rated"), do: gettext("No rated events open for registration.")
  defp open_empty("unrated"), do: gettext("No unrated events open for registration.")
  defp open_empty(_all), do: gettext("Nothing is open for registration.")

  defp more_path(_show), do: ~p"/events"

  defp more_label(_show), do: gettext("All events")

  # Now's lines: what to do, and where (the event's You, or the head's Run)
  defp inbox_text(%{kind: :publish_motion, room: room}),
    do: gettext("Publish the motion - %{room}", room: room_label(room))

  defp inbox_text(%{kind: :submit_ballot, room: room}),
    do: gettext("Submit the ballot - %{room}", room: room_label(room))

  defp inbox_text(%{kind: :give_feedback, room: room}),
    do: gettext("Give feedback on your adjudicator - %{room}", room: room_label(room))

  defp inbox_text(%{kind: :debating, room: room}) do
    if room["Motion"],
      do: gettext("The motion is out - %{room}", room: room_label(room)),
      else: gettext("You debate in %{room}", room: room_label(room))
  end

  defp inbox_text(%{kind: :make_draw}), do: gettext("Check people in and make the draw")

  defp inbox_text(%{kind: :finish}),
    do: gettext("Every ballot and feedback is in - finish the event")

  defp inbox_text(%{kind: :owed, counts: %{ballots: ballots, feedback: feedback}}) do
    [
      ballots > 0 && ngettext("%{count} ballot owed", "%{count} ballots owed", ballots),
      feedback > 0 && ngettext("%{count} feedback owed", "%{count} feedback owed", feedback)
    ]
    |> Enum.filter(& &1)
    |> case do
      [] -> gettext("The event is running")
      owed -> gettext("The event is running: %{owed}", owed: Enum.join(owed, ", "))
    end
  end

  defp inbox_href(%{kind: kind, event: event}) when kind in [:make_draw],
    do: event_run_path(event, :registration)

  defp inbox_href(%{kind: kind, event: event}) when kind in [:owed, :finish],
    do: event_run_path(event, :debates)

  defp inbox_href(%{event: event}), do: event_you_path(event)

  defp inbox_id(%{kind: kind, event: event, room: room}),
    do: "now-#{kind}-#{event.uuid}" <> if(room, do: "-#{room["id"]}", else: "")
end
