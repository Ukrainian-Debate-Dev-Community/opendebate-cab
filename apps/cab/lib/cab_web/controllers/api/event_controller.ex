defmodule CabWeb.Api.EventController do
  use CabWeb, :controller

  alias Cab.Events
  alias CabWeb.{ClubScope, EventFormat}

  action_fallback CabWeb.Api.FallbackController

  plug ClubScope, [source: :club, require: :owner] when action == :create
  plug ClubScope, [source: :event, require: :public] when action == :show

  plug ClubScope,
       [source: :event, require: :owner]
       when action in [
              :finish,
              :delete,
              :close_signups,
              :reopen_signups,
              :start,
              :reopen_registration,
              :room_count
            ]

  # GET /api/cab/v1/events?rated=&guests=&club=&format=&status=&mine=&limit=
  # - events across clubs as the viewer may see them (Cab.Events.list/2):
  # the Events list, from cab's rows only
  def index(conn, params) do
    filters = Map.take(params, ~w(rated guests club q format status mine limit))

    with {:ok, events} <- Events.list(conn.assigns.current_user, filters) do
      json(conn, %{events: Enum.map(events, &listed/1)})
    end
  end

  defp listed(event) do
    %{
      uuid: event.uuid,
      rated: event.rated,
      guests: event.guests,
      name: event.name,
      format: event.format,
      status: event.status,
      club: %{uuid: event.club.uuid, name: event.club.name},
      scheduled_at: event.scheduled_at,
      started_at: event.started_at,
      finished_at: event.finished_at,
      signups_count: event.signups_count,
      max_participants: event.max_participants,
      winner: event.winner_name
    }
  end

  # POST /api/cab/v1/clubs/:uuid/events
  # {"name": optional, "date": "YYYY-MM-DD" optional, "time": "HH:MM" optional,
  #  "format": "bp" | "aus" optional (BP),
  #  "rated": true asks a platform admin to rate it (then no guests),
  #  "guests": false takes only signed-in people (default true)}
  def create(conn, params) do
    user = conn.assigns.current_user
    format = params["format"] || "bp"

    with {:ok, scheduled_at} <- Events.parse_schedule(params["date"], params["time"]),
         true <-
           Cab.Format.available?(format, user.node_user_id) ||
             {:error, %{format: gettext("That format can't be chosen now.")}},
         {:ok, event} <-
           Events.open(user, conn.assigns.club, params["name"], scheduled_at, nil, format, %{
             rated: params["rated"] == true,
             guests: params["guests"] != false and params["rated"] != true
           }) do
      conn
      |> put_status(201)
      |> json(%{
        uuid: event.uuid,
        rated: event.rated,
        guests: event.guests,
        scheduled_at: event.scheduled_at
      })
    end
  end

  # GET /api/cab/v1/events/:uuid - the event as anyone may read it: names,
  # stage, rooms, motions and results, no engine ids or accounts. The
  # club head also gets every room's and person's `id` (their API calls
  # address rooms and people by it); a room's chair gets them for the
  # room they chair, which the ballot call needs; everyone gets the id
  # of their own registration, to leave it.
  def show(conn, _params) do
    %{event: event, club: club, current_user: user} = conn.assigns

    with {:ok, state} <- Events.state(event) do
      head? = Cab.Clubs.covers?(conn.assigns.club_role, :owner)
      ids? = fn room -> head? or (user != nil and Events.room_chair?(room, user)) end

      json(conn, %{
        uuid: event.uuid,
        rated: event.rated,
        guests: event.guests,
        club_uuid: club.uuid,
        name: state.engine_event["name"],
        format: event.format,
        stage: state.stage,
        scheduled_at: event.scheduled_at,
        signups_closed_at: event.signups_closed_at,
        short_link: Events.short_url(event),
        signups: Enum.map(state.signups, &public_signup(&1, head?, user)),
        rooms:
          Enum.map(
            state.rooms,
            &public_room(&1, state.signups, ids?.(&1), Cab.Format.of(event))
          ),
        winner: Events.winner_from_rooms(state.rooms),
        winners:
          Enum.map(
            Events.winners_by_room(state.rooms),
            fn {room, name} -> %{room: "R#{room["no"]}", team: name} end
          )
      })
    end
  end

  # the head sees every id; anyone else only their own (to leave)
  defp public_signup(participant, head?, user) do
    own? = user != nil and Events.own_participant?(participant, user)

    %{name: participant["display_name"], role: participant["role"]}
    |> with_id(participant["id"], head? or own?)
  end

  defp public_room(room, signups, ids?, format) do
    motion = room["Motion"]

    %{
      no: room["no"],
      status: room["status"],
      motion:
        motion &&
          %{
            text: motion["motion_text"],
            infoslide: motion["infoslide"],
            keyword: motion["keyword"],
            prep_until: room["prep_until"]
          },
      adjudicator: EventFormat.judge_name(room, signups),
      teams:
        for room_team <- EventFormat.sorted_teams(room) do
          %{
            # the side's code: OG OO CG CO in BP, GOV OPP in Australs
            side: String.upcase(Cab.Format.side(format, room_team["position"] || 1) || ""),
            name: get_in(room_team, ["Team", "name"]),
            rank: room_team["rank"],
            points: EventFormat.team_points(room_team),
            speakers: public_speakers(room_team, ids?)
          }
        end
    }
    |> with_id(room["id"], ids?)
  end

  # a speaker per speech, in speaking order; ids for those who act on it
  defp public_speakers(room_team, ids?) do
    slots = Enum.sort_by(room_team["RoomSpeakers"] || [], &{&1["rank"] || 0, &1["id"] || 0})

    room_team
    |> EventFormat.speeches()
    |> Enum.zip(slots)
    |> Enum.map(fn {speech, slot} ->
      %{name: speech.name, score: speech.points, iron: speech.iron}
      |> with_id(get_in(slot, ["EventParticipant", "id"]), ids?)
    end)
  end

  defp with_id(map, id, true), do: Map.put(map, :id, id)
  defp with_id(map, _id, _ids?), do: map

  # POST /api/cab/v1/events/:uuid/start {"rooms": [...]} - M9's one
  # action: closes registration and creates the rooms from the
  # allocator state (the spec is REQUIRED; nothing is auto-placed)
  def start(conn, %{"rooms" => rooms_spec}) when is_list(rooms_spec) do
    with {:ok, count} <-
           Events.start(conn.assigns.current_user, conn.assigns.event, rooms_spec) do
      json(conn, %{uuid: conn.assigns.event.uuid, stage: :running, rooms_created: count})
    end
  end

  def start(conn, _params) do
    conn
    |> put_status(422)
    |> json(%{
      error: "validation failed",
      details: %{rooms: "the allocator spec is required; nothing is allocated automatically"}
    })
  end

  # POST /api/cab/v1/events/:uuid/reopen-registration - pending rooms
  # die, the public window opens again
  def reopen_registration(conn, _params) do
    with {:ok, event} <-
           Events.reopen_registration(conn.assigns.current_user, conn.assigns.event) do
      json(conn, %{uuid: event.uuid, stage: :signup})
    end
  end

  # PUT /api/cab/v1/events/:uuid/room-count {"rooms": 1..20 | "automatic"
  # | null} - the allocator's room count, set by hand or automatic again;
  # 409 once the rooms are made
  def room_count(conn, %{"rooms" => rooms}) do
    with {:ok, event} <- Events.set_draft_rooms(conn.assigns.event, rooms),
         {:ok, state} <- Events.state(event) do
      json(conn, %{
        uuid: event.uuid,
        rooms: Events.rooms_for(event, state.signups),
        automatic: is_nil(event.draft_rooms)
      })
    end
  end

  def room_count(_conn, _params),
    do: {:error, %{rooms: "rooms is required: 1 to #{Events.max_rooms()}, or \"automatic\""}}

  # POST /api/cab/v1/events/:uuid/close-signups - flow-2's explicit
  # "sign-ups close" edge; 409 unless the event is :signup
  def close_signups(conn, _params) do
    with {:ok, event} <- Events.close_signups(conn.assigns.event) do
      json(conn, %{uuid: event.uuid, stage: :closed})
    end
  end

  # POST /api/cab/v1/events/:uuid/reopen-signups - 409 unless :closed
  def reopen_signups(conn, _params) do
    with {:ok, event} <- Events.reopen_signups(conn.assigns.event) do
      json(conn, %{uuid: event.uuid, stage: :signup})
    end
  end

  # POST /api/cab/v1/events/:uuid/finish
  def finish(conn, _params) do
    with :ok <- Events.finish(conn.assigns.current_user, conn.assigns.event) do
      json(conn, %{uuid: conn.assigns.event.uuid, status: "completed"})
    end
  end

  # DELETE /api/cab/v1/events/:uuid - head deletes an event nobody
  # signed up for: engine event archived, gateway row removed; 409 once
  # it has sign-ups, rooms or ballots, or finished
  def delete(conn, _params) do
    with {:ok, _event} <- Events.cancel(conn.assigns.current_user, conn.assigns.event) do
      json(conn, %{uuid: conn.assigns.event.uuid, status: "cancelled"})
    end
  end
end
