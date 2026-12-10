defmodule CabWeb.EventLive do
  @moduledoc """
  `/events/:event_uuid` - a spar's page, live: public, stage-aware,
  re-read whenever the spar announces a change (signups, rooms,
  motions, ballots, finish). Its tabs lead a participant to You (their
  seat, motion, ballot, feedback) and the club's head to Run.
  """
  use CabWeb, :live_view

  alias Cab.Accounts.User
  alias Cab.Events

  @impl true
  def mount(_params, _session, socket) do
    %{club: club, spar: spar, club_role: club_role} = socket.assigns
    event = %{spar | club: club}
    if connected?(socket), do: Events.subscribe(event)

    {:ok,
     socket
     |> assign(:event, event)
     |> assign(:run, Cab.Clubs.covers?(club_role, :owner))
     |> assign(:short_url, Events.short_url(event))
     |> load()}
  end

  @impl true
  def handle_info({:event_state, _uuid, state}, socket), do: {:noreply, show(socket, state)}
  def handle_info({:event_changed, _uuid}, socket), do: {:noreply, load(socket)}
  def handle_info({:draft_changed, _uuid, _draft}, socket), do: {:noreply, socket}

  @impl true
  def render(assigns), do: CabWeb.EventPageHTML.show(assigns)

  defp show(socket, state) do
    %{current_user: user, club: club} = socket.assigns
    my_signup = my_signup(state, user)

    # the finish arrives as a broadcast: read the row again so the
    # feedback rules see it
    event =
      if state.stage == :done and is_nil(socket.assigns.event.finished_at),
        do: %{Events.get_for_club(club, socket.assigns.event.uuid) | club: club},
        else: socket.assigns.event

    socket
    |> assign(:event, event)
    |> assign(:state, state)
    |> assign(:winners, Events.winners_by_room(state.rooms))
    |> assign_feedback(event, state, user)
    |> assign(:my_signup, my_signup)
    |> assign(:guest, user != nil and Map.get(user, :guest, false))
    |> assign(:my_room_id, my_room_id(state, user, my_signup))
    |> assign(:you, my_signup != nil or chairs?(state, user))
    |> assign(:page_title, "#{club.name} — #{state.engine_event["name"]}")
  end

  # an adjudicator sees the feedback on them once the event is finished
  defp assign_feedback(socket, _session, _state, nil),
    do: assign(socket, on_me: [], my_average: nil)

  defp assign_feedback(socket, event, state, user) do
    on_me = Cab.Feedback.on_adjudicator(event, state, user)

    assign(socket,
      on_me: on_me,
      my_average: on_me != [] && Cab.Feedback.my_average(event, state, user)
    )
  end

  defp load(socket) do
    %{event: event, club: club} = socket.assigns

    case Events.state(event) do
      {:ok, state} ->
        show(socket, state)

      {:error, _message} ->
        # the event vanished (cancelled) or the engine is down -
        # back to the club page, which degrades gracefully
        socket
        |> put_flash(:error, gettext("This event is unavailable right now."))
        |> redirect(to: ~p"/c/#{club.uuid}")
    end
  end

  defp chairs?(%{rooms: rooms}, %User{} = user),
    do: Enum.any?(rooms, &Events.room_chair?(&1, user))

  defp chairs?(_state, _user), do: false

  defp my_signup(%{signups: signups}, %User{} = user),
    do: Enum.find(signups, &Events.own_participant?(&1, user))

  defp my_signup(_state, _user), do: nil

  # the row tint: the room carrying the viewer's participant (speaker
  # slot or chair)
  defp my_room_id(%{stage: :running, rooms: rooms}, user, my_signup) do
    my_pid = my_signup && my_signup["id"]

    Enum.find_value(rooms, fn room ->
      speaking =
        is_integer(my_pid) and
          Enum.any?(room["RoomTeams"] || [], fn room_team ->
            Enum.any?(
              room_team["RoomSpeakers"] || [],
              &(get_in(&1, ["EventParticipant", "id"]) == my_pid)
            )
          end)

      if speaking or (user && Events.room_chair?(room, user)), do: room["id"]
    end)
  end

  defp my_room_id(_state, _user, _my_signup), do: nil
end
