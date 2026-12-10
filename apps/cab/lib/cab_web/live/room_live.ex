defmodule CabWeb.RoomLive do
  @moduledoc """
  `/c/:club_uuid/s/:event_uuid/rooms/:id` - the club head's room
  page, live: the draw, the motion the moment it is published (with
  the prep clock), the ballot state, the motion form and the ballot
  link. Anyone else works on the spar's You (`CabWeb.Hub`). The motion and the ballot stay REST posts to their
  routes.
  """
  use CabWeb, :live_view

  alias Cab.Events

  @impl true
  def mount(%{"event_uuid" => event_uuid, "id" => id}, _session, socket) do
    case CabWeb.Hub.away(socket.assigns.club_role, event_uuid) do
      nil ->
        mount_room(event_uuid, id, socket)

      path ->
        {:ok,
         socket
         |> put_flash(:info, CabWeb.Hub.notice())
         |> redirect(to: path)}
    end
  end

  defp mount_room(event_uuid, id, socket) do
    club = socket.assigns.club

    with {room_id, ""} <- Integer.parse(id),
         %{} = event <- Events.get_for_club(club, event_uuid) do
      event = %{event | club: club}
      if connected?(socket), do: Events.subscribe(event)

      {:ok,
       socket
       |> assign(:event, event)
       |> assign(:room_id, room_id)
       |> load()}
    else
      _ -> raise CabWeb.NotFoundError
    end
  end

  @impl true
  def handle_info({:event_state, _uuid, state}, socket),
    do: {:noreply, show(socket, {:ok, state})}

  def handle_info({:event_changed, _uuid}, socket), do: {:noreply, load(socket)}
  def handle_info({:draft_changed, _uuid, _draft}, socket), do: {:noreply, socket}

  @impl true
  def render(assigns), do: CabWeb.EventPageHTML.room(assigns)

  defp load(socket), do: show(socket, Events.state(socket.assigns.event))

  defp show(socket, read) do
    %{room_id: room_id, club: club} = socket.assigns

    with {:ok, state} <- read,
         %{} = room <- Enum.find(state.rooms, &(&1["id"] == room_id)) do
      socket
      |> assign(:state, state)
      |> assign(:room, room)
      |> assign(:can_act, can_act?(room, socket.assigns))
      |> assign(:can_edit_ballot, can_edit_ballot?(room, socket.assigns))
      |> assign(:page_title, "#{club.name} — #{room_label(room)}")
    else
      nil ->
        if socket.assigns[:room], do: rooms_gone(socket), else: raise(CabWeb.NotFoundError)

      {:error, _message} ->
        socket
        |> put_flash(:error, gettext("This event is unavailable right now."))
        |> redirect(to: ~p"/c/#{club.uuid}")
    end
  end

  # the room was rebuilt away (registration reopened) while open
  defp rooms_gone(socket) do
    %{event: event} = socket.assigns

    socket
    |> put_flash(:info, gettext("The rooms were deleted. Back to the event."))
    |> redirect(to: event_path(event.uuid))
  end

  # a confirmed ballot is the head's to edit (the chair's while open),
  # same rule as Cab.Events.submit_ballot/4
  defp can_edit_ballot?(%{"status" => "confirmed"}, %{club_role: role}),
    do: Cab.Clubs.covers?(role, :owner)

  defp can_edit_ballot?(%{"status" => status} = room, assigns)
       when status in ["pending", "judging", "completed"],
       do: Events.motion?(room) and can_act?(room, assigns)

  defp can_edit_ballot?(_room, _assigns), do: false

  defp can_act?(room, %{current_user: user, club_role: role}) do
    (user != nil and Events.room_chair?(room, user)) or Cab.Clubs.covers?(role, :owner)
  end
end
