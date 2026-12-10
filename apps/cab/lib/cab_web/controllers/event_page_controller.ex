defmodule CabWeb.EventPageController do
  @moduledoc """
  The event page's REST actions (the page itself is
  `CabWeb.EventLive`): cancel a registration, the room page, the
  motion and the ballot.

  Its actions are identity-gated, not tree-gated: cancel removes only
  the viewer's OWN registration, the ballot opens only for the room's
  chair (or the head) - which is exactly how a guest (session identity
  adopted via `/l/:code`) registers out or judges through this page.
  """

  use CabWeb, :controller

  alias Cab.Accounts.User
  alias Cab.Events
  alias Cab.Events.Event
  alias CabWeb.BallotForm

  plug CabWeb.ClubScope, source: :club, require: :public

  # POST .../signups/:participant_id/remove - the viewer cancels
  # their OWN registration (member or guest alike; the context
  # authorises owner-or-self)
  # (from=club: cancelled in the club page's registration section,
  # which is where the viewer goes back to)
  def cancel_signup(
        conn,
        %{"event_uuid" => event_uuid, "participant_id" => participant_id} = params
      ) do
    club = conn.assigns.club

    back = fn event ->
      if params["from"] == "club",
        do: ~p"/c/#{club.uuid}?#{[event: event.uuid]}" <> "#register",
        else: event_path(event.uuid)
    end

    with %User{} = user <- conn.assigns.current_user,
         %Event{} = event <- Events.get_for_club(club, event_uuid),
         {pid, ""} <- Integer.parse(participant_id),
         :ok <- Events.remove_signup(user, %{event | club: club}, pid) do
      conn
      |> put_flash(:info, gettext("Registration cancelled."))
      |> redirect(to: back.(event))
    else
      nil ->
        signin_or_404(conn, event_uuid)

      {:error, :forbidden} ->
        conn |> CabWeb.ErrorHTML.respond(403)

      {:error, :conflict, message} ->
        bounce(conn, event_uuid, message)

      {:error, message} ->
        bounce(conn, event_uuid, error_message(message))

      _ ->
        conn |> CabWeb.ErrorHTML.respond(404)
    end
  end

  # POST .../rooms/:id/motion - chair or head sets this room's motion
  def motion(conn, %{"event_uuid" => event_uuid, "id" => id} = params) do
    with_chaired_room(conn, event_uuid, id, fn conn, event, room ->
      attrs =
        %{infoslide: presence(params["infoslide"]), keyword: presence(params["keyword"])}
        |> Enum.reject(fn {_k, v} -> is_nil(v) end)
        |> Map.new()

      case Events.set_room_motion(
             conn.assigns.current_user,
             event,
             room["id"],
             params["motion_text"],
             attrs
           ) do
        {:ok, _} ->
          set_prep(event, room, params)

          conn
          |> put_flash(
            :info,
            if(room["Motion"],
              do: gettext("Motion updated."),
              else: gettext("Motion published.")
            )
          )
          |> redirect(to: ~p"/c/#{conn.assigns.club.uuid}/s/#{event.uuid}/rooms/#{room["id"]}")

        {:error, message} ->
          conn
          |> put_flash(:error, error_message(message))
          |> redirect(to: ~p"/c/#{conn.assigns.club.uuid}/s/#{event.uuid}/rooms/#{room["id"]}")
      end
    end)
  end

  # GET .../rooms/:id/ballot - the room judge's ballot (chair or head)
  def ballot(conn, %{"id" => id} = params) do
    CabWeb.Hub.head_page(conn, fn conn ->
      with_chaired_room(conn, params["event_uuid"], id, fn conn, event, room ->
        if Events.motion?(room),
          do: render_ballot(conn, event, room, nil, nil),
          else: motion_first(conn, event, room)
      end)
    end)
  end

  # no motion, no ballot: back to the room, where the motion is set
  defp motion_first(conn, event, room) do
    conn
    |> put_flash(:error, gettext("Publish the room's motion first."))
    |> redirect(to: ~p"/c/#{conn.assigns.club.uuid}/s/#{event.uuid}/rooms/#{room["id"]}")
  end

  # POST .../rooms/:id/ballot - redirect + flash, amber re-render
  def submit_ballot(conn, %{"id" => id} = params) do
    with_chaired_room(conn, params["event_uuid"], id, fn conn, event, room ->
      scores = BallotForm.scores_from_params(params["ballot"], Cab.Format.of(event))

      case Events.submit_ballot(conn.assigns.current_user, event, room["id"], scores) do
        :ok ->
          conn
          |> put_flash(:info, gettext("Ballot submitted."))
          |> redirect(to: event_path(event.uuid))

        {:error, :forbidden} ->
          conn |> CabWeb.ErrorHTML.respond(403)

        {:error, %{scores: message}} ->
          conn
          |> put_status(422)
          |> render_ballot(event, room, params["ballot"], message)

        {:error, message} ->
          conn
          |> put_status(422)
          |> render_ballot(event, room, params["ballot"], error_message(message))
      end
    end)
  end

  # An empty field (a first publish, or a motion from before the
  # timer) sets prep to end 15 minutes from now; a typed time moves it
  # only when it changed. The browser sends the end as UTC.
  defp set_prep(event, room, params) do
    typed = params["prep_until"] |> to_string() |> String.trim()

    cond do
      typed == "" ->
        Events.set_prep_until(
          event,
          room["id"],
          DateTime.add(DateTime.utc_now(), 15, :minute)
        )

      true ->
        case DateTime.from_iso8601(typed) do
          {:ok, ends_at, _offset} ->
            unless same_minute?(ends_at, room["prep_until"]),
              do: Events.set_prep_until(event, room["id"], ends_at)

          _unreadable ->
            :keep
        end
    end
  end

  defp same_minute?(_ends_at, nil), do: false

  defp same_minute?(ends_at, current) do
    {:ok, current, _offset} = DateTime.from_iso8601(current)

    DateTime.truncate(ends_at, :second) |> Map.put(:second, 0) ==
      DateTime.truncate(current, :second) |> Map.put(:second, 0)
  end

  defp render_ballot(conn, event, room, ballot_params, error) do
    render(conn, :ballot,
      event: event,
      room: room,
      teams: BallotForm.teams(room, Cab.Format.of(event), ballot_params),
      format: Cab.Format.of(event),
      error: error,
      page_title: gettext("Ballot — %{room}", room: CabWeb.EventFormat.room_label(room))
    )
  end

  # Resolves the room INSIDE this event and gates it: only the
  # room's chair (member or guest) or the head sees a ballot page;
  # anonymous hits the auth wall (P1).
  defp with_chaired_room(conn, event_uuid, id, fun) do
    club = conn.assigns.club

    with {room_id, ""} <- Integer.parse(id || ""),
         %Event{} = event <- Events.get_for_club(club, event_uuid || ""),
         {:ok, state} <- Events.state(%{event | club: club}),
         %{} = room <- Enum.find(state.rooms, &(&1["id"] == room_id)) do
      user = conn.assigns.current_user

      cond do
        user == nil ->
          conn
          |> put_flash(:error, gettext("Please sign in."))
          |> redirect(to: ~p"/signin")
          |> halt()

        Events.room_chair?(room, user) or Cab.Clubs.covers?(conn.assigns.club_role, :owner) ->
          fun.(conn, %{event | club: club}, room)

        true ->
          conn |> CabWeb.ErrorHTML.respond(403)
      end
    else
      _ -> conn |> CabWeb.ErrorHTML.respond(404)
    end
  end

  defp signin_or_404(conn, event_uuid) do
    case {conn.assigns.current_user, Events.get_for_club(conn.assigns.club, event_uuid)} do
      {nil, %Event{}} ->
        conn
        |> put_flash(:error, gettext("Please sign in."))
        |> redirect(to: ~p"/signin")
        |> halt()

      _ ->
        conn |> CabWeb.ErrorHTML.respond(404)
    end
  end

  defp bounce(conn, event_uuid, message) do
    conn
    |> put_flash(:error, message)
    |> redirect(to: event_path(event_uuid))
  end

  defp presence(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp presence(_value), do: nil

  defp error_message(message) when is_binary(message), do: message
  defp error_message(_other), do: gettext("This event is unavailable right now.")
end
