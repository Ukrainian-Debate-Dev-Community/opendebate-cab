defmodule CabWeb.ShortLinkController do
  @moduledoc """
  Short links (`Cab.ShortLinks`): `/<code>` opens its target - a cab
  path, a URL on an allowed host, or an event (the club page's
  registration section while it takes sign-ups, else its page); `/<code>/<n>`
  opens room n of an event (rooms are numbered inside the event).
  Anything that is not a live code is a plain 404.
  """
  use CabWeb, :controller

  alias Cab.Events
  alias Cab.Events.Event

  # GET /:short
  def event(conn, %{"short" => short}) do
    case Cab.ShortLinks.resolve(short) do
      {:path, path} -> redirect(conn, to: path)
      {:url, url} -> redirect(conn, external: url)
      {:event, %Event{club: %{archived_at: nil}} = event} -> open_event(conn, event)
      _ -> CabWeb.ErrorHTML.respond(conn, 404)
    end
  end

  # while it takes sign-ups an event's link opens the club page's
  # registration section for it; after that, the event page
  defp open_event(conn, event) do
    if Events.stage_of(event) == :signup,
      do: redirect(conn, to: CabWeb.ClubPublicController.register_path(event)),
      else: redirect(conn, to: event_path(event.uuid))
  end

  # GET /:short/:room
  def room(conn, %{"short" => short, "room" => room}) do
    with_event(conn, short, fn event ->
      page = event_path(event.uuid)

      with {no, ""} when no > 0 <- Integer.parse(room),
           id when is_integer(id) <- Events.room_id_by_number(event, no) do
        redirect(conn, to: ~p"/c/#{event.club.uuid}/s/#{event.uuid}/rooms/#{id}")
      else
        _ ->
          conn
          |> put_flash(
            :info,
            gettext("Room %{room} is not open yet; here is the event.", room: room)
          )
          |> redirect(to: page)
      end
    end)
  end

  # room links exist for events only
  defp with_event(conn, short, fun) do
    case Cab.ShortLinks.resolve(short) do
      {:event, %Event{club: %{archived_at: nil}} = event} -> fun.(event)
      _ -> CabWeb.ErrorHTML.respond(conn, 404)
    end
  end
end
