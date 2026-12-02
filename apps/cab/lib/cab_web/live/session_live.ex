defmodule CabWeb.SessionLive do
  @moduledoc """
  `/spars/:session_uuid` - a spar's page, live: public, stage-aware,
  re-read whenever the spar announces a change (signups, rooms,
  motions, ballots, finish). Its tabs lead a participant to You (their
  seat, motion, ballot, feedback) and the club's head to Run.
  """
  use CabWeb, :live_view

  alias Cab.Accounts.User
  alias Cab.Sessions

  @impl true
  def mount(_params, _session, socket) do
    %{club: club, spar: spar, club_role: club_role} = socket.assigns
    session = %{spar | club: club}
    if connected?(socket), do: Sessions.subscribe(session)

    {:ok,
     socket
     |> assign(:session, session)
     |> assign(:run, Cab.Clubs.covers?(club_role, :owner))
     |> assign(:short_url, Sessions.short_url(session))
     |> load()}
  end

  @impl true
  def handle_info({:session_state, _uuid, state}, socket), do: {:noreply, show(socket, state)}
  def handle_info({:session_changed, _uuid}, socket), do: {:noreply, load(socket)}
  def handle_info({:draft_changed, _uuid, _draft}, socket), do: {:noreply, socket}

  @impl true
  def render(assigns), do: CabWeb.SessionPageHTML.show(assigns)

  defp show(socket, state) do
    %{current_user: user, club: club} = socket.assigns
    my_signup = my_signup(state, user)

    # the finish arrives as a broadcast: read the row again so the
    # feedback rules see it
    session =
      if state.stage == :done and is_nil(socket.assigns.session.finished_at),
        do: %{Sessions.get_for_club(club, socket.assigns.session.uuid) | club: club},
        else: socket.assigns.session

    socket
    |> assign(:session, session)
    |> assign(:state, state)
    |> assign(:winners, Sessions.winners_by_room(state.rooms))
    |> assign_feedback(session, state, user)
    |> assign(:my_signup, my_signup)
    |> assign(:guest, user != nil and Map.get(user, :guest, false))
    |> assign(:my_room_id, my_room_id(state, user, my_signup))
    |> assign(:you, my_signup != nil or chairs?(state, user))
    |> assign(:page_title, "#{club.name} — #{state.engine_event["name"]}")
  end

  # an adjudicator sees the feedback on them once the session is finished
  defp assign_feedback(socket, _session, _state, nil),
    do: assign(socket, on_me: [], my_average: nil)

  defp assign_feedback(socket, session, state, user) do
    on_me = Cab.Feedback.on_adjudicator(session, state, user)

    assign(socket,
      on_me: on_me,
      my_average: on_me != [] && Cab.Feedback.my_average(session, state, user)
    )
  end

  defp load(socket) do
    %{session: session, club: club} = socket.assigns

    case Sessions.state(session) do
      {:ok, state} ->
        show(socket, state)

      {:error, _message} ->
        # the session vanished (cancelled) or the engine is down -
        # back to the club page, which degrades gracefully
        socket
        |> put_flash(:error, gettext("This spar is unavailable right now."))
        |> redirect(to: ~p"/c/#{club.uuid}")
    end
  end

  defp chairs?(%{rooms: rooms}, %User{} = user),
    do: Enum.any?(rooms, &Sessions.room_chair?(&1, user))

  defp chairs?(_state, _user), do: false

  defp my_signup(%{signups: signups}, %User{} = user),
    do: Enum.find(signups, &Sessions.own_participant?(&1, user))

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

      if speaking or (user && Sessions.room_chair?(room, user)), do: room["id"]
    end)
  end

  defp my_room_id(_state, _user, _my_signup), do: nil
end
