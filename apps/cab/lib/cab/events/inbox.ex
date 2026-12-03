defmodule Cab.Events.Inbox do
  @moduledoc """
  What a person must do now, across every event - My page's Now. Each
  item is `%{kind, event, club, room, due, counts}`; `due` marks what the
  person owes (the tab's gold dot), the rest is news or progress.

  As a participant, from their seats (`CabWeb.Seats`: a seat is a room
  they sit in, with its feedback state):

    * `:publish_motion` - they chair a room with no motion yet (due)
    * `:submit_ballot` - they chair a room whose motion is out and
      whose ballot is not in (due)
    * `:give_feedback` - their team owes feedback on the adjudicator (due)
    * `:debating` - they speak in a room still debating (news)

  As the approved head of a club (not for a guest's link), from the
  club's unfinished events:

    * `:make_draw` - sign-ups are closed: check people in, make the draw (due)
    * `:owed` - the spar runs; `counts` says how many ballots and
      feedback the rooms still owe (progress)
    * `:finish` - every ballot and feedback is in (due)

  Owed items first, then by date.
  """

  alias Cab.Accounts.User
  alias Cab.Clubs
  alias Cab.Events.{Event, Live, Query, Rooms}

  @doc "The items for `user` from their `seats`; `heads?: false` leaves the head's out."
  def for_user(%User{} = user, seats, opts \\ []) do
    seat_items = Enum.flat_map(seats, &seat_item/1)
    head_items = if Keyword.get(opts, :heads?, true), do: head_items(user), else: []

    (seat_items ++ head_items)
    |> Enum.sort_by(&{not &1.due, date(&1.event), &1.event.id})
  end

  defp seat_item(%{role: :chair, room: room} = seat) do
    cond do
      ballot_in?(room) -> []
      Rooms.motion?(room) -> [item(:submit_ballot, seat, true)]
      true -> [item(:publish_motion, seat, true)]
    end
  end

  defp seat_item(%{role: :speaker, feedback: :open} = seat),
    do: [item(:give_feedback, seat, true)]

  defp seat_item(%{role: :speaker, room: room} = seat) do
    if ballot_in?(room), do: [], else: [item(:debating, seat, false)]
  end

  defp seat_item(_seat), do: []

  defp item(kind, seat, due),
    do: %{kind: kind, event: seat.event, club: seat.club, room: seat.room, due: due, counts: %{}}

  defp head_items(user) do
    for %{role: "head", status: "approved", club: club} <- Clubs.list_user_memberships(user),
        is_nil(club.archived_at),
        event <- Query.list_for_club(club),
        item <- head_item(%{event | club: club}),
        do: item
  end

  defp head_item(%Event{} = event) do
    case Live.stage_of(event) do
      :closed -> [head(:make_draw, event, true, %{})]
      :running -> running(event)
      _signup_or_done -> []
    end
  end

  # what the rooms still owe, read from the engine (one read per running spar)
  defp running(event) do
    case Live.state(event) do
      {:ok, state} ->
        feedback =
          if Enum.any?(state.rooms, &ballot_in?/1), do: Cab.Feedback.all(event), else: []

        ballots = Enum.count(state.rooms, &(not ballot_in?(&1)))
        owed_feedback = length(Cab.Feedback.missing(state, feedback))

        if ballots == 0 and owed_feedback == 0 and state.rooms != [],
          do: [head(:finish, event, true, %{})],
          else: [head(:owed, event, false, %{ballots: ballots, feedback: owed_feedback})]

      _engine_down ->
        []
    end
  end

  defp head(kind, event, due, counts),
    do: %{kind: kind, event: event, club: event.club, room: nil, due: due, counts: counts}

  defp ballot_in?(room), do: room["status"] in ["completed", "confirmed"]

  defp date(%Event{} = event),
    do: DateTime.to_unix(event.scheduled_at || event.inserted_at || ~U[2000-01-01 00:00:00Z])
end
