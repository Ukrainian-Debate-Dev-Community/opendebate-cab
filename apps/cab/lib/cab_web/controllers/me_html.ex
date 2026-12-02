defmodule CabWeb.MeHTML do
  @moduledoc """
  /me - profile, invitations, my clubs and schedule, engine stats
  verbatim, history; and a member's saved answers for one club.
  """
  use CabWeb, :html

  import Ui.FormComponents,
    only: [
      answer_name: 1,
      block_type: 1,
      field_label: 1,
      input_type: 1,
      placeholder: 1,
      prompt: 1
    ]

  embed_templates "me_html/*"

  @doc "My page's dot: owed as Now says (a head's work too), news from the seats."
  def tab_dot(seats, inbox),
    do: %{CabWeb.SeatHTML.tab_dot(seats) | due: Enum.any?(inbox, & &1.due)}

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
    do: gettext("Every ballot and feedback is in - finish the spar")

  defp inbox_text(%{kind: :owed, counts: %{ballots: ballots, feedback: feedback}}) do
    [
      ballots > 0 && ngettext("%{count} ballot owed", "%{count} ballots owed", ballots),
      feedback > 0 && ngettext("%{count} feedback owed", "%{count} feedback owed", feedback)
    ]
    |> Enum.filter(& &1)
    |> case do
      [] -> gettext("The spar is running")
      owed -> gettext("The spar is running: %{owed}", owed: Enum.join(owed, ", "))
    end
  end

  defp inbox_href(%{kind: kind, event: event}) when kind in [:make_draw],
    do: spar_run_path(event, :registration)

  defp inbox_href(%{kind: kind, event: event}) when kind in [:owed, :finish],
    do: spar_run_path(event, :debates)

  defp inbox_href(%{event: event}), do: spar_you_path(event)

  defp inbox_id(%{kind: kind, event: event, room: room}),
    do: "now-#{kind}-#{event.uuid}" <> if(room, do: "-#{room["id"]}", else: "")

  # the Next event column, written out as words - no pills anywhere
  defp tonight_words(nil), do: gettext("quiet")

  defp tonight_words({event, :signup, _rooms}) do
    if Cab.Events.full?(event),
      do: gettext("registration full"),
      else: gettext("registration open")
  end

  defp tonight_words({_session, :closed, _rooms}), do: gettext("registration closed")

  defp tonight_words({_session, :running, _rooms}), do: gettext("running")

  # engine numbers shown with fixed decimals, as the engine once sent them
  defp fixed(value, decimals) when is_number(value),
    do: :erlang.float_to_binary(value / 1, decimals: decimals)

  defp fixed(value, _decimals), do: value

  # a role as people read it: club roles and event roles
  defp role_word("head"), do: gettext("head")
  defp role_word("member"), do: gettext("member")
  defp role_word("speaker"), do: gettext("speaker")
  defp role_word("adjudicator"), do: gettext("adjudicator")
  defp role_word(other), do: other
end
