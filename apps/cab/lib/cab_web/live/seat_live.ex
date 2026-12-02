defmodule CabWeb.SeatLive do
  @moduledoc """
  `/spars/:session_uuid/you` - a spar's You tab, live: the viewer's part
  in this spar. Registered: whether the head checked them in. Seated:
  the room, the draw, the motion and its prep; the chair publishes the
  motion and submits the ballot, a speaker's team sends feedback
  (`CabWeb.Seats`, shared with My page). An account or a guest's link.
  """
  use CabWeb, :live_view

  alias Cab.{Clubs, Sessions}

  on_mount {CabWeb.LiveScope, :signed_in}

  @impl true
  def mount(_params, _session, socket) do
    %{club: club, spar: spar, club_role: club_role} = socket.assigns
    session = %{spar | club: club}
    if connected?(socket), do: Sessions.subscribe(session)

    {:ok,
     socket
     |> assign(:session, session)
     |> assign(:seat_spar, session.id)
     |> assign(:run, Clubs.covers?(club_role, :owner))
     |> assign(ballot_drafts: %{}, feedback_drafts: %{})
     |> load()}
  end

  @impl true
  def handle_event(name, params, socket),
    do: CabWeb.Seats.handle_event(name, params, socket)

  @impl true
  def handle_info({:session_state, _uuid, _state}, socket), do: {:noreply, load(socket)}
  def handle_info({:session_changed, _uuid}, socket), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def render(assigns), do: CabWeb.SeatHTML.show(assigns)

  defp load(socket) do
    %{session: session, club: club, current_user: user} = socket.assigns

    # the finish arrives as a broadcast: read the row again
    session = %{Sessions.get_by_uuid(session.uuid) | club: club}

    case Sessions.state(session) do
      {:ok, state} ->
        my_signup = Enum.find(state.signups, &Sessions.own_participant?(&1, user))

        socket
        |> assign(:session, session)
        |> assign(:state, state)
        |> assign(:my_signup, my_signup)
        |> assign(:checked_in, my_signup != nil and Sessions.checked_in?(my_signup))
        |> CabWeb.Seats.load()
        |> assign(:page_title, "#{gettext("You")} — #{state.engine_event["name"]}")

      {:error, _message} ->
        socket
        |> put_flash(:error, gettext("This spar is unavailable right now."))
        |> redirect(to: ~p"/c/#{club.uuid}")
    end
  end
end
