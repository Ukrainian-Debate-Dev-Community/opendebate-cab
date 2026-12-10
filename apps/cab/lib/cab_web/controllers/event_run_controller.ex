defmodule CabWeb.EventRunController do
  @moduledoc """
  The club head's actions on one event, under the event's Run
  (`/events/:event_uuid/run/...`, whatever club runs it): start, close
  and reopen registration, the start time and the limit, adding and
  removing people, rooms, finish and reopen, delete, the guests'
  responses. Each answers by going back to Run (`CabWeb.EventRunLive`)
  with a flash.
  """
  use CabWeb, :controller

  alias Cab.{Links, Events}
  alias Cab.Events.Event

  plug CabWeb.ClubScope, source: :event, require: :owner
  plug :put_view, html: CabWeb.OwnerHTML

  # POST /events/:event_uuid/run/start - the gold action:
  # closes registration and creates the rooms from the dragged
  # allocator state (only the room count was automatic)
  def start(conn, %{"event_uuid" => event_uuid} = params) do
    with_event(conn, event_uuid, fn event ->
      case params["rooms"] do
        %{} = rooms ->
          case Events.start(
                 conn.assigns.current_user,
                 event,
                 compose_spec(rooms, Cab.Format.of(event))
               ) do
            {:ok, count} -> {:ok, gettext("Event started with %{count} room(s).", count: count)}
            error -> error
          end

        _missing ->
          {:error, gettext("Drag people into the rooms first. Nobody is placed automatically.")}
      end
    end)
  end

  # POST /events/:event_uuid/run/reopen-registration - from a
  # running event with all rooms still pending: rooms die, the
  # public window opens again
  def reopen_registration(conn, %{"event_uuid" => event_uuid}) do
    with_event(conn, event_uuid, fn event ->
      case Events.reopen_registration(conn.assigns.current_user, event) do
        {:ok, _event} -> {:ok, gettext("Rooms deleted. Registration is open again.")}
        error -> error
      end
    end)
  end

  # POST /events/:event_uuid/run/close-signups
  def close_signups(conn, %{"event_uuid" => event_uuid}) do
    with_event(conn, event_uuid, fn event ->
      case Events.close_signups(event) do
        {:ok, _event} ->
          {:ok, gettext("Registration closed. Drag people into the rooms when ready.")}

        error ->
          error
      end
    end)
  end

  # POST /events/:event_uuid/run/reopen-signups
  def reopen_signups(conn, %{"event_uuid" => event_uuid}) do
    with_event(conn, event_uuid, fn event ->
      case Events.reopen_signups(event) do
        {:ok, _event} -> {:ok, gettext("Registration reopened.")}
        error -> error
      end
    end)
  end

  # POST /events/:event_uuid/run/limit {"max_participants"} -
  # while sign-ups are open; empty = no limit
  def set_limit(conn, %{"event_uuid" => event_uuid} = params) do
    with_event(conn, event_uuid, fn event ->
      case Events.set_max_participants(event, params["max_participants"]) do
        {:ok, %Event{max_participants: nil}} -> {:ok, gettext("Participant limit removed.")}
        {:ok, _event} -> {:ok, gettext("Participant limit saved.")}
        error -> error
      end
    end)
  end

  # POST /events/:event_uuid/run/guests {"guests"} - guests may
  # register ("yes") or not; never in a rated event
  def set_guests(conn, %{"event_uuid" => event_uuid} = params) do
    with_event(conn, event_uuid, fn event ->
      case Events.set_guests(event, params["guests"] == "yes") do
        {:ok, %Event{guests: true}} -> {:ok, gettext("Guests may register.")}
        {:ok, _event} -> {:ok, gettext("Only people who sign in may register now.")}
        error -> error
      end
    end)
  end

  # POST /events/:event_uuid/run/schedule {"date", "time",
  # "zone"} - the planned start, moved or cleared
  def reschedule(conn, %{"event_uuid" => event_uuid} = params) do
    with_event(conn, event_uuid, fn event ->
      with {:ok, scheduled_at} <- parse_schedule(conn, params),
           {:ok, _event} <- Events.reschedule(event, scheduled_at) do
        {:ok, gettext("Start time saved.")}
      end
    end)
  end

  # the date/time block's wall clock, in the zone it was typed in
  defp parse_schedule(conn, params) do
    zone = Cab.TimeZones.for_form(params["zone"], conn.assigns.current_user)
    Events.parse_schedule(params["date"], params["time"], zone)
  end

  # POST /events/:event_uuid/run/signups {"q"} - the add field
  # without JavaScript: an exact member username signs them up, an
  # exact registered user is invited, anything else becomes a guest
  def add_person(conn, %{"event_uuid" => event_uuid} = params) do
    with_event(conn, event_uuid, fn event ->
      with {:ok, state} <- Events.state(event) do
        add_resolved(
          conn.assigns.current_user,
          event,
          Cab.Invitations.resolve(conn.assigns.club, event, state.signups, params["q"])
        )
      end
    end)
  end

  @doc false
  def add_resolved(head, event, resolved) do
    case resolved do
      {:member, user} ->
        with {:ok, _} <-
               Events.claim_place(event, fn ->
                 Events.signup_for(head, event, user.username)
               end),
             do: {:ok, gettext("Registered %{name}.", name: CabWeb.Ui.person_name(user))}

      {:user, user} ->
        with {:ok, _} <-
               Events.claim_place(event, fn -> Cab.Invitations.invite(head, event, user) end) do
          added =
            gettext("%{name} is in the event. They accept on their home page.",
              name: CabWeb.Ui.person_name(user)
            )

          {:ok, added <> " " <> invitation_mail(user, event)}
        end

      {:guest, name} ->
        with {:ok, link} <-
               Events.claim_place(event, fn -> Links.register_guest(event, name) end),
             do:
               {:ok,
                gettext("%{name} added as a guest. Personal link: %{url}",
                  name: link.user.name,
                  url: url(~p"/l/#{link.code}")
                )}

      nil ->
        {:error,
         gettext("Type a member's name, a user's exact username or email, or a guest's name.")}
    end
  end

  # the invite stands whether or not the e-mail goes out
  defp invitation_mail(%{email: email}, _session) when email in [nil, ""], do: ""

  defp invitation_mail(user, event) do
    event = Cab.Repo.preload(event, :club)

    case CabWeb.Emails.invitation(user, event, event.club) do
      :ok -> gettext("We e-mailed them.")
      {:error, _reason} -> gettext("The e-mail could not be sent.")
    end
  end

  # POST /events/:event_uuid/run/signups/:participant_id/remove
  def remove_signup(conn, %{"event_uuid" => event_uuid, "participant_id" => participant_id}) do
    with_event(conn, event_uuid, fn event ->
      case Integer.parse(participant_id) do
        {participant_id, ""} ->
          case Events.remove_signup(conn.assigns.current_user, event, participant_id) do
            :ok -> {:ok, gettext("Registration removed.")}
            error -> error
          end

        _ ->
          {:error, gettext("That person isn't in this event.")}
      end
    end)
  end

  # POST /events/:event_uuid/run/rooms - the allocator form
  # at :closed; the head's explicit composition, never auto-paired
  def make_rooms(conn, %{"event_uuid" => event_uuid} = params) do
    with_event(conn, event_uuid, fn event ->
      case params["rooms"] do
        %{} = rooms ->
          case Events.make_rooms(
                 conn.assigns.current_user,
                 event,
                 compose_spec(rooms, Cab.Format.of(event))
               ) do
            {:ok, count} -> {:ok, gettext("%{count} room(s) created.", count: count)}
            error -> error
          end

        _missing ->
          {:error, gettext("Drag people into the rooms first. Nobody is placed automatically.")}
      end
    end)
  end

  # the dnd page posts rooms[i][og|oo|cg|co][1|2] + rooms[i][judge]
  # (empty slots post ""); the API takes the canonical
  # {"adjudicator_participant_id", "teams"} shape directly. Rows left
  # entirely empty (an unused "+ room" row) are dropped.
  defp compose_spec(%{} = rooms, format) do
    rooms
    |> Enum.sort_by(fn {index, _room} ->
      case Integer.parse(index) do
        {i, ""} -> i
        _ -> 0
      end
    end)
    |> Enum.map(fn {_index, room} ->
      %{
        "adjudicator_participant_id" => presence(room["judge"]),
        "teams" =>
          for side <- format.sides do
            team = room[side] || %{}

            1..format.seats
            |> Enum.map(&presence(team[Integer.to_string(&1)]))
            |> Enum.reject(&is_nil/1)
          end
      }
    end)
    |> Enum.reject(&empty_room?/1)
  end

  defp compose_spec(other, _format), do: other

  defp empty_room?(%{"adjudicator_participant_id" => nil, "teams" => teams}),
    do: Enum.all?(teams, &(&1 == []))

  defp empty_room?(_room), do: false

  defp presence(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp presence(value), do: value

  # POST /events/:event_uuid/run/rooms/delete - rebuild:
  # pending rooms go away so the head can recompose
  def delete_rooms(conn, %{"event_uuid" => event_uuid}) do
    with_event(conn, event_uuid, fn event ->
      case Events.delete_rooms(conn.assigns.current_user, event) do
        {:ok, count} ->
          {:ok, gettext("%{count} room(s) deleted. Allocate the rooms again.", count: count)}

        error ->
          error
      end
    end)
  end

  # GET /events/:event_uuid/run/delete - the confirm step
  # before deleting an event nobody signed up for (no sign-ups, rooms
  # or ballots); any other event goes back to its page with the reason
  def confirm_delete(conn, %{"event_uuid" => event_uuid}) do
    case Events.get_for_club(conn.assigns.club, event_uuid) do
      %Event{} = event ->
        back = event_run_path(event.uuid)

        case Events.state(%{event | club: conn.assigns.club}) do
          {:ok, state} ->
            case Events.deletion_refusal(state) do
              nil ->
                render(conn, :delete_event,
                  current: event,
                  name: event.name || state.engine_event["name"],
                  page_title: gettext("%{club} - Delete event", club: conn.assigns.club.name)
                )

              message ->
                flash_error(conn, back, message)
            end

          {:error, message} ->
            flash_error(conn, back, message)
        end

      nil ->
        conn |> CabWeb.ErrorHTML.respond(404)
    end
  end

  # POST /events/:event_uuid/run/cancel - deletes the event
  # (twin of DELETE /api/cab/v1/sessions/:uuid); refused with the
  # reason once anyone signed up, rooms exist or it finished
  def cancel_event(conn, %{"event_uuid" => event_uuid}) do
    case Events.get_for_club(conn.assigns.club, event_uuid) do
      %Event{} = event ->
        case Events.cancel(conn.assigns.current_user, event) do
          {:ok, _event} ->
            conn
            |> put_flash(:info, gettext("Event deleted."))
            |> redirect(to: ~p"/c/#{conn.assigns.club.uuid}/owner")

          {:error, :conflict, message} ->
            conn
            |> put_flash(:error, message)
            |> redirect(to: event_run_path(event.uuid))

          {:error, message} ->
            conn
            |> put_flash(:error, error_message(message))
            |> redirect(to: event_run_path(event.uuid))
        end

      nil ->
        conn |> CabWeb.ErrorHTML.respond(404)
    end
  end

  # GET /events/:event_uuid/run/responses - the guests'
  # answers to the club's registration form, one row per guest; twin of
  # GET /api/cab/v1/sessions/:uuid/responses. cab's own rows only.
  def responses(conn, %{"event_uuid" => event_uuid}) do
    case Events.get_for_club(conn.assigns.club, event_uuid) do
      %Event{} = event ->
        %{columns: columns, rows: rows} = Links.responses(event)

        render(conn, :responses,
          current: event,
          columns: columns,
          rows: rows,
          page_title:
            gettext("%{club} - Responses - %{event}",
              club: conn.assigns.club.name,
              event: event.name
            )
        )

      nil ->
        conn |> CabWeb.ErrorHTML.respond(404)
    end
  end

  # GET /events/:event_uuid/run/responses/csv - the same rows
  # as a spreadsheet file
  def responses_csv(conn, %{"event_uuid" => event_uuid}) do
    case Events.get_for_club(conn.assigns.club, event_uuid) do
      %Event{} = event ->
        filename = CabWeb.ResponsesCsv.filename(conn.assigns.club, event)

        conn
        |> put_resp_content_type("text/csv")
        |> put_resp_header("content-disposition", CabWeb.ResponsesCsv.disposition(filename))
        |> CabWeb.Caching.no_store()
        |> send_resp(200, CabWeb.ResponsesCsv.encode(Links.responses(event)))

      nil ->
        conn |> CabWeb.ErrorHTML.respond(404)
    end
  end

  # POST /events/:event_uuid/run/finish - results live on
  # the public event page
  # POST /events/:event_uuid/run/reopen - a finished event runs again
  # (its results stay); back to the head's page on its Debates
  def reopen_event(conn, %{"event_uuid" => event_uuid}) do
    case Events.get_for_club(conn.assigns.club, event_uuid) do
      %Event{} = event ->
        back = event_run_path(event.uuid)

        case Events.reopen_event(conn.assigns.current_user, event) do
          :ok ->
            conn
            |> put_flash(:info, gettext("Event reopened. Finish it again when you are done."))
            |> redirect(to: back)

          {:error, :conflict, message} ->
            conn |> put_flash(:error, message) |> redirect(to: back)

          {:error, message} ->
            conn |> put_flash(:error, error_message(message)) |> redirect(to: back)
        end

      nil ->
        conn |> CabWeb.ErrorHTML.respond(404)
    end
  end

  def finish(conn, %{"event_uuid" => event_uuid}) do
    case Events.get_for_club(conn.assigns.club, event_uuid) do
      %Event{} = event ->
        case Events.finish(conn.assigns.current_user, event) do
          :ok ->
            conn
            |> put_flash(:info, gettext("Event finished."))
            |> redirect(to: event_path(event.uuid))

          {:error, :conflict, message} ->
            conn
            |> put_flash(:error, message)
            |> redirect(to: event_run_path(event.uuid))

          {:error, message} ->
            conn
            |> put_flash(:error, error_message(message))
            |> redirect(to: event_run_path(event.uuid))
        end

      nil ->
        conn |> CabWeb.ErrorHTML.respond(404)
    end
  end

  defp with_event(conn, event_uuid, fun) do
    case Events.get_for_club(conn.assigns.club, event_uuid) do
      %Event{} = event ->
        back = event_run_path(event.uuid)

        case fun.(event) do
          {:ok, info} -> conn |> put_flash(:info, info) |> redirect(to: back)
          {:error, :conflict, message} -> flash_error(conn, back, message)
          {:error, message} -> flash_error(conn, back, message)
        end

      nil ->
        conn |> CabWeb.ErrorHTML.respond(404)
    end
  end

  defp flash_error(conn, back, message) do
    conn
    |> put_flash(:error, error_message(message))
    |> redirect(to: back)
  end

  defp error_message(message) when is_binary(message), do: message
  defp error_message(%{rooms: message}), do: message
  defp error_message(%{name: message}), do: message
  defp error_message(other), do: inspect(other)
end
