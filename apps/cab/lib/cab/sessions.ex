defmodule Cab.Sessions do
  @moduledoc """
  Routine club sessions: a gateway row (public uuid) over a one-round
  engine event. Debate state (signups, rooms, ballots) lives in the
  engine and `state/1` reads it for the live pages. cab records the
  lifecycle facts it performs itself - open, rooms made, finish and
  the winner - on the row, so lists never walk the engine
  (`stage_of/1`, `club_sessions/1`, `archive/1`).
  """

  import Ecto.Query

  require Logger
  use Gettext, backend: CabWeb.Gettext

  alias Cab.Accounts
  alias Cab.Accounts.User
  alias Cab.Clubs
  alias Cab.Clubs.Club
  alias Cab.{EngineApi, Format, Repo}
  alias Cab.Sessions.Session

  # the most rooms the head may set by hand: well past any club night,
  # and an empty room is refused at Start anyway
  @max_rooms 20
  # the most characters a session name and a motion's parts have (the
  # engine caps the keyword at 32 itself)
  @name_max 120
  @motion_max 1000
  @infoslide_max 5000
  @keyword_max 32
  # the engine needs a role on every participant; signups enter as
  # speakers and Start re-roles whoever the head dragged into a chair
  @signup_role "speaker"
  # what a removed person's engine row keeps instead of their name
  @removed_name "removed"

  # ---------------------------------------------------------------
  # Rows
  # ---------------------------------------------------------------

  @doc """
  Live updates: every write that changes what a session page shows
  announces it on the session's topic; live pages re-read the state.
  """
  def subscribe(%Session{uuid: uuid}), do: Phoenix.PubSub.subscribe(Cab.PubSub, topic(uuid))

  @doc """
  Announces a change to everyone watching the session. The writer reads
  the engine state ONCE and pushes it, so a hundred open pages cost the
  engine one read instead of a hundred; pages fall back to reading it
  themselves only when that read failed.
  """
  def broadcast(%Session{uuid: uuid} = session) do
    if watched?(uuid) do
      # the first writer becomes the reader; writers arriving while it
      # reads only count themselves, and the reader reads once more for
      # all of them - twenty simultaneous ballots cost a read or two
      if :ets.update_counter(:cab_session_changes, uuid, 1, {uuid, 0}) == 1 do
        try do
          publish_until_settled(session, 1)
        rescue
          error ->
            # never leave the session stuck as "being read"
            :ets.insert(:cab_session_changes, {uuid, 0})
            reraise error, __STACKTRACE__
        end
      end
    else
      Phoenix.PubSub.broadcast(Cab.PubSub, topic(uuid), {:session_changed, uuid})
    end

    :ok
  end

  defp publish_until_settled(%Session{uuid: uuid} = session, seen) do
    message =
      with %Session{} = fresh <- get_by_uuid(uuid),
           {:ok, state} <- state(%{fresh | club: session_club(session)}) do
        {:session_state, uuid, state}
      else
        _ -> {:session_changed, uuid}
      end

    Phoenix.PubSub.broadcast(Cab.PubSub, topic(uuid), message)

    case :ets.update_counter(:cab_session_changes, uuid, -seen) do
      0 -> :ok
      pending -> publish_until_settled(session, pending)
    end
  end

  # nobody watching (API-only writes, tests) = no state read at all
  defp watched?(uuid), do: Registry.lookup(Cab.PubSub, topic(uuid)) != []

  # a drag changes only cab's draft: owner pages take the new draft,
  # nothing reads the engine
  defp broadcast_draft({:ok, %Session{uuid: uuid, draft_allocation: draft}} = result) do
    Phoenix.PubSub.broadcast(Cab.PubSub, topic(uuid), {:draft_changed, uuid, draft})
    result
  end

  defp broadcast_draft(result), do: result

  defp topic(uuid), do: "session:" <> uuid

  # cab's record of the engine's sign-up count moves with each add
  # (+1) or removal (-1) it makes; `claim_place/2` resets it from the
  # engine
  defp count_signups(result, %Session{id: id}, delta) when is_integer(id) do
    if result == :ok or match?({:ok, _}, result) do
      from(s in Session,
        where: s.id == ^id,
        update: [set: [signups_count: fragment("greatest(? + ?, 0)", s.signups_count, ^delta)]]
      )
      |> Repo.update_all([])
    end

    result
  end

  defp count_signups(result, _session, _delta), do: result

  defp notify(result, session) do
    if result == :ok or match?({:ok, _}, result), do: broadcast(session)
    result
  end

  @doc "The session's short link, e.g. https://cab.example.org/k7m2q9 (room n appended)."
  def short_url(%Session{} = session, room_no \\ nil),
    do: Cab.ShortLinks.short_url(session, room_no)

  @doc """
  The engine id of room number `no` (rooms are numbered by creation
  order): one rooms read when the round is known, else the full state.
  """
  def room_id_by_number(%Session{room_ids: [_ | _] = ids}, no), do: Enum.at(ids, no - 1)

  def room_id_by_number(%Session{engine_round_id: round_id} = session, no)
      when is_integer(round_id) do
    with {:ok, actor} <- Clubs.club_actor(session_club(session)),
         {:ok, rooms} <- EngineApi.list_rooms(actor, round_id) do
      rooms |> Enum.map(& &1["id"]) |> Enum.sort() |> Enum.at(no - 1)
    else
      _ -> nil
    end
  end

  def room_id_by_number(%Session{} = session, no) do
    with {:ok, state} <- state(session),
         %{"id" => id} <- Enum.find(state.rooms, &(&1["no"] == no)),
         do: id,
         else: (_ -> nil)
  end

  def get_by_uuid(uuid) do
    case Ecto.UUID.cast(uuid) do
      {:ok, uuid} -> Repo.one(from s in Session, where: s.uuid == ^uuid, preload: :club)
      :error -> nil
    end
  end

  @doc "The club's sessions, latest date first (scheduled, else opened)."
  def list_for_club(%Club{} = club) do
    Repo.all(
      from s in Session,
        where: s.club_id == ^club.id,
        order_by: [desc: coalesce(s.scheduled_at, s.inserted_at), desc: s.id]
    )
  end

  @doc """
  The club's sessions taking sign-ups (not closed, started or
  finished), nearest scheduled date first (unscheduled last, newest
  first) - the club page's registration section offers each.
  """
  def open_for_club(%Club{} = club) do
    Repo.all(
      from s in Session,
        where:
          s.club_id == ^club.id and is_nil(s.finished_at) and is_nil(s.started_at) and
            is_nil(s.signups_closed_at),
        order_by: [asc_nulls_last: s.scheduled_at, desc: s.id]
    )
  end

  @doc """
  The club's session people are looking for: a running one, else the
  unfinished one with the nearest scheduled date (unscheduled last),
  else the one finished last; nil for a club with no sessions.
  """
  def focus_for_club(%Club{} = club), do: current_for_club(club) || last_finished(club)

  defp last_finished(club) do
    Repo.one(
      from s in Session,
        where: s.club_id == ^club.id and not is_nil(s.finished_at),
        order_by: [desc: s.finished_at, desc: s.id],
        limit: 1
    )
  end

  @doc "The club's session with this uuid, or nil - guards cross-club ids."
  def get_for_club(%Club{} = club, uuid) do
    case get_by_uuid(uuid) do
      %Session{club_id: club_id} = session when club_id == club.id -> session
      _ -> nil
    end
  end

  @doc "Rooms made per club, as `%{club_id => count}` (cab's records)."
  def room_counts(club_ids) do
    Repo.all(
      from s in Session,
        where: s.club_id in ^club_ids,
        group_by: s.club_id,
        select: {s.club_id, sum(s.rooms_count)}
    )
    |> Map.new()
  end

  @doc "Session counts for the given club ids, as `%{club_id => count}` (front-page directory)."
  def session_counts(club_ids) do
    Repo.all(
      from s in Session,
        where: s.club_id in ^club_ids,
        group_by: s.club_id,
        select: {s.club_id, count(s.id)}
    )
    |> Map.new()
  end

  # ---------------------------------------------------------------
  # Lifecycle
  # ---------------------------------------------------------------

  @doc """
  Opens a session: a one-round event in the club's engine organisation,
  ready for sign-ups, plus the gateway row. Motions are NOT set here -
  each room's judge sets their own room's motion once rooms are made.
  `scheduled_at` is the optional planned start (UTC) - see
  `parse_schedule/2` for the form's date/time pair; `max_participants`
  the optional limit on sign-ups (`parse_participant_limit/1`);
  `format` the debate format (a Cab.Format key, BP by default).
  """
  def open(
        %User{} = head,
        %Club{} = club,
        name,
        scheduled_at \\ nil,
        max_participants \\ nil,
        format \\ "bp"
      ) do
    with {:ok, name} <- check_name(name),
         name = name || "Club session #{Date.utc_today()}",
         {:ok, actor} <- owner_actor(head, club),
         {:ok, engine_event} <- EngineApi.create_event(actor, club.engine_organisation_id, name),
         {:ok, round} <- EngineApi.create_round(actor, engine_event["id"], "Club round", 1) do
      %Session{
        club_id: club.id,
        opened_by_user_id: head.id,
        engine_event_id: engine_event["id"],
        engine_round_id: round["id"],
        name: engine_event["name"] || name,
        scheduled_at: scheduled_at,
        max_participants: max_participants,
        format: format
      }
      |> Session.changeset()
      |> Repo.insert()
      |> with_short_link()
      |> with_feedback_form(club)
    end
  end

  @doc """
  A typed session name, cleaned: `{:ok, name}`, `{:ok, nil}` when
  nothing visible is typed (`open/5` names the session after the
  date), or `{:error, message}`.
  """
  def check_name(name), do: Cab.Text.check(name, max: @name_max)

  # the session's short link exists from the start (shared, printed)
  defp with_short_link({:ok, session} = result) do
    {:ok, _link} = Cab.ShortLinks.link(session)
    result
  end

  defp with_short_link(error), do: error

  # the club-night feedback form goes onto the new event; should the
  # engine refuse now, it is added when feedback is first needed
  defp with_feedback_form({:ok, session}, club) do
    case Cab.Feedback.ensure_form(%{session | club: club}) do
      :ok -> :ok
      error -> Logger.warning("feedback form not set for #{session.uuid}: #{inspect(error)}")
    end

    {:ok, session}
  end

  defp with_feedback_form(error, _club), do: error

  @doc """
  Parses the schedule form's optional date ("YYYY-MM-DD") and time
  ("HH:MM") as a wall clock in `zone` (`Cab.TimeZones`; the API's are
  UTC) into a `scheduled_at` UTC datetime. No date -> `{:ok, nil}` (a
  time alone is ignored); malformed input -> `{:error, message}`.
  """
  def parse_schedule(date, time, zone \\ "Etc/UTC") do
    case presence(date) do
      nil ->
        {:ok, nil}

      date_string ->
        with {:ok, date} <- parse_date(date_string),
             {:ok, time} <- parse_time(presence(time)) do
          {:ok, Cab.TimeZones.to_utc(NaiveDateTime.new!(date, time), zone)}
        end
    end
  end

  @doc """
  Parses a form's participant limit: blank -> `{:ok, nil}` (no limit),
  a whole number above zero -> `{:ok, number}`, anything else ->
  `{:error, message}`.
  """
  def parse_participant_limit(limit) when limit in [nil, ""], do: {:ok, nil}
  def parse_participant_limit(limit) when is_integer(limit) and limit > 0, do: {:ok, limit}

  def parse_participant_limit(limit) when is_binary(limit) do
    case {String.trim(limit), Integer.parse(String.trim(limit))} do
      {"", _} -> {:ok, nil}
      {_, {number, ""}} -> parse_participant_limit(number)
      _ -> parse_participant_limit(:invalid)
    end
  end

  def parse_participant_limit(_limit),
    do:
      {:error,
       dgettext(
         "errors",
         "The participant limit is a whole number above zero, or empty for none."
       )}

  @doc """
  The head sets the participant limit (or clears it with `nil`) while
  sign-ups are open, never below the people already signed up. Records
  the engine's
  sign-up count on the row too. Returns `{:ok, session}`,
  `{:error, :conflict, message}` or `{:error, message}`.
  """
  def set_max_participants(%Session{} = session, limit) do
    result =
      with {:ok, limit} <- parse_participant_limit(limit),
           {:ok, state} <- state(session),
           :ok <- require_stage(state, :signup),
           :ok <- require_room_for(limit, length(state.signups)) do
        Repo.transaction(fn ->
          locked = Repo.one!(from s in Session, where: s.id == ^session.id, lock: "FOR UPDATE")

          locked
          |> Session.limit_changeset(limit)
          |> Ecto.Changeset.change(signups_count: length(state.signups))
          |> Repo.update()
          |> case do
            {:ok, saved} -> saved
            {:error, changeset} -> Repo.rollback(changeset)
          end
        end)
      end

    notify(result, session)
  end

  @doc """
  Moves the planned start (`parse_schedule/3`; nil clears it): only
  before the session starts, sign-ups or not - members see the new
  time on the club page. Returns `{:ok, session}` or
  `{:error, :conflict, message}`.
  """
  def reschedule(%Session{} = session, scheduled_at) do
    result =
      with {:ok, state} <- state(session) do
        case state.stage do
          stage when stage in [:signup, :closed] ->
            session
            |> Ecto.Changeset.change(scheduled_at: scheduled_at)
            |> Repo.update()

          _stage ->
            {:error, :conflict,
             dgettext("errors", "The start time can only change before the spar starts.")}
        end
      end

    notify(result, session)
  end

  defp require_room_for(limit, count) when is_integer(limit) and limit < count,
    do:
      {:error,
       dngettext(
         "errors",
         "%{count} person is already signed up: the limit cannot be lower.",
         "%{count} people are already signed up: the limit cannot be lower.",
         count
       )}

  defp require_room_for(_limit, _count), do: :ok

  @doc """
  A sign-up (`fun`, the engine sign-up) taken only while the session
  has a place: self-registration and the head adding people alike. The session row is locked (`SELECT ... FOR
  UPDATE`) and the engine's sign-ups counted under the lock, so two
  people racing for the last place go one after the other and the
  second finds it taken. Returns `fun`'s result, or `{:error,
  :conflict, message}` when the session is full.
  """
  def claim_place(%Session{} = session, fun) do
    club = session_club(session)

    {:ok, result} =
      Repo.transaction(
        fn ->
          locked = Repo.one!(from s in Session, where: s.id == ^session.id, lock: "FOR UPDATE")

          with :ok <- require_place(%{locked | club: club}) do
            fun.()
          end
        end,
        timeout: :timer.seconds(60)
      )

    result
  end

  defp require_place(%Session{max_participants: nil}), do: :ok

  defp require_place(%Session{max_participants: max} = session) do
    with {:ok, state} <- state(session) do
      # the count lists read follows the engine's
      record(session, signups_count: length(state.signups))

      if length(state.signups) < max,
        do: :ok,
        else: {:error, :conflict, dgettext("errors", "Registration is full.")}
    end
  end

  @doc """
  Is the session full - a limit set and reached? From cab's record of
  the sign-ups, no engine call (`claim_place/2` counts the engine's).
  """
  def full?(%Session{max_participants: max, signups_count: count}),
    do: is_integer(max) and count >= max

  @doc "The places left under the session's limit, or nil without one."
  def places_left(%Session{max_participants: nil}), do: nil
  def places_left(%Session{max_participants: max, signups_count: count}), do: max(max - count, 0)

  defp parse_date(string) do
    case Date.from_iso8601(string) do
      {:ok, date} -> {:ok, date}
      _ -> {:error, dgettext("errors", "Enter the date as YYYY-MM-DD.")}
    end
  end

  defp parse_time(nil), do: {:ok, ~T[00:00:00]}

  # a time picker may add seconds ("HH:MM:SS")
  defp parse_time(string) do
    case Time.from_iso8601(if String.length(string) <= 5, do: string <> ":00", else: string) do
      {:ok, time} -> {:ok, time}
      _ -> {:error, dgettext("errors", "Enter the time as HH:MM.")}
    end
  end

  @doc """
  The head explicitly closes sign-ups (flow-2's "sign-ups close" edge):
  only possible while `:signup`; rooms are then composed from the
  final attendance. Returns `{:ok, session}` or
  `{:error, :conflict, message}` - the 409 gate.
  """
  def close_signups(%Session{} = session) do
    result =
      with {:ok, state} <- state(session) do
        case state.stage do
          :signup ->
            session
            |> Ecto.Changeset.change(signups_closed_at: DateTime.utc_now(:second))
            |> Repo.update()

          _stage ->
            {:error, :conflict,
             dgettext("errors", "Registration can only be closed while it is open.")}
        end
      end

    notify(result, session)
  end

  @doc """
  REOPEN REGISTRATION (M9): from a running session whose rooms are
  still all pending - the rooms (and their temporary teams) are
  deleted and the public window opens again.
  """
  def reopen_registration(%User{} = head, %Session{} = session) do
    with {:ok, _count} <- delete_rooms(head, session),
         {:ok, reopened} <- reopen_signups(session) do
      {:ok, reopened}
    end
  end

  @doc """
  START SESSION (M9): one gold action - closes public registration
  and creates the rooms FROM THE ALLOCATOR STATE. Only the room
  COUNT is ever automatic (unless the head sets it, see
  `set_draft_rooms/2`); people are placed by the head's drag,
  never by cab. If room creation fails the window reopens, so the
  session stays at :signup with the error on the page.
  """
  def start(%User{} = head, %Session{} = session, rooms_spec) do
    with {:ok, closed} <- close_signups(session) do
      closed = %{closed | club: session.club}

      case make_rooms(head, closed, rooms_spec) do
        {:ok, _count} = ok ->
          ok

        error ->
          reopen_signups(closed)
          error
      end
    end
  end

  @doc """
  THE ALLOCATOR DRAFT (server-held): the head drops a person on a
  slot - `"<room>:<side>:<seat>"` for speakers (the session format's
  sides and seats: `og|oo|cg|co` and `1|2` in BP, `gov|opp` and
  `1|2|3` in Australs), `"<room>:judge"` for the chair. Registration carries no role, so
  anyone fits any slot - the drag decides who judges. The person
  leaves any previous slot; an occupied target sends its occupant to
  that previous slot (a swap) or back to the tray. Editable while
  the session is :signup or :closed. Returns `{:ok, session}`.
  """
  def place(%Session{} = session, participant_id, slot) when is_integer(participant_id) do
    session = get_by_uuid(session.uuid)

    result =
      with {:ok, state} <- state(session),
           :ok <- require_draftable(state),
           {:ok, _person} <- find_participant(state.signups, participant_id),
           rooms = rooms_for(session, state.signups),
           {:ok, _room, _side} <- parse_slot(slot, rooms, Format.of(session)) do
        edit_draft(session, fn current ->
          draft = clean_draft(current, state.signups, rooms)
          from = Enum.find_value(draft, fn {key, pid} -> pid == participant_id && key end)
          occupant = draft[slot]

          draft
          |> Map.delete(from)
          |> Map.put(slot, participant_id)
          |> then(fn d ->
            if occupant && occupant != participant_id && from,
              do: Map.put(d, from, occupant),
              else: d
          end)
        end)
      end

    broadcast_draft(result)
  end

  @doc "Sends a person from the draft back to the tray."
  def unplace(%Session{} = session, participant_id) when is_integer(participant_id) do
    session = get_by_uuid(session.uuid)

    result =
      edit_draft(session, fn current ->
        current
        |> Enum.reject(fn {_key, pid} -> pid == participant_id end)
        |> Map.new()
      end)

    broadcast_draft(result)
  end

  # read-modify-write of the draft under a row lock: two owner tabs
  # dragging at the same moment must not overwrite each other
  defp edit_draft(%Session{id: id}, change) do
    Repo.transaction(fn ->
      locked = Repo.one!(from s in Session, where: s.id == ^id, lock: "FOR UPDATE")

      case save_draft(locked, change.(locked.draft_allocation || %{})) do
        {:ok, saved} -> saved
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  @doc """
  The draft as the allocator renders it: only people still signed
  up, only slots inside today's room count (`rooms_for/2`).
  """
  def draft(%Session{} = session, signups),
    do: clean_draft(session.draft_allocation, signups, rooms_for(session, signups))

  @doc """
  The head sets the allocator's ROOM COUNT by hand: 1 to #{@max_rooms}
  rooms (a whole number, or its digits), or `nil` / "automatic" to let
  it follow the sign-ups again (`room_count/1`). People placed in rooms
  past the new count go back to the tray. Editable while the session
  is :signup or :closed, like the draft itself. Returns
  `{:ok, session}`, `{:error, :conflict, message}` or a changeset-style
  `{:error, %{rooms: message}}`.
  """
  def set_draft_rooms(%Session{} = session, rooms) do
    session = get_by_uuid(session.uuid)

    result =
      with {:ok, rooms} <- parse_draft_rooms(rooms),
           {:ok, state} <- state(session),
           :ok <- require_draftable(state) do
        Repo.transaction(fn ->
          locked = Repo.one!(from s in Session, where: s.id == ^session.id, lock: "FOR UPDATE")
          count = rooms_for(%{locked | draft_rooms: rooms}, state.signups)

          locked
          |> Ecto.Changeset.change(
            draft_rooms: rooms,
            draft_allocation: clean_draft(locked.draft_allocation, state.signups, count)
          )
          |> Repo.update()
          |> case do
            {:ok, saved} -> saved
            {:error, changeset} -> Repo.rollback(changeset)
          end
        end)
      end

    notify(result, session)
  end

  defp parse_draft_rooms(rooms) when rooms in [nil, "automatic"], do: {:ok, nil}

  defp parse_draft_rooms(rooms) when is_integer(rooms) and rooms in 1..@max_rooms,
    do: {:ok, rooms}

  defp parse_draft_rooms(rooms) when is_binary(rooms) do
    case Integer.parse(String.trim(rooms)) do
      {count, ""} -> parse_draft_rooms(count)
      _ -> parse_draft_rooms(:invalid)
    end
  end

  defp parse_draft_rooms(_rooms),
    do:
      {:error,
       %{
         rooms:
           dgettext("errors", "The number of rooms is 1 to %{max}, or automatic.",
             max: @max_rooms
           )
       }}

  @doc "The most rooms the head may set by hand."
  def max_rooms, do: @max_rooms

  @doc "The most characters of a session name and a motion's parts, for the forms."
  def max_lengths,
    do: %{
      name: @name_max,
      motion_text: @motion_max,
      infoslide: @infoslide_max,
      keyword: @keyword_max
    }

  @doc """
  START SESSION from the server-held draft: the draft becomes the
  rooms spec for `start/3`; on success the draft is cleared.
  """
  def start_from_draft(%User{} = head, %Session{} = session) do
    from_draft(session, &start(head, &1, &2))
  end

  @doc """
  At :closed (registration already closed), the draft becomes the
  rooms exactly like `start_from_draft/2`, without touching the window.
  """
  def make_rooms_from_draft(%User{} = head, %Session{} = session) do
    from_draft(session, &make_rooms(head, &1, &2))
  end

  defp from_draft(%Session{} = session, create) do
    session = get_by_uuid(session.uuid)

    with {:ok, state} <- state(session),
         rooms = rooms_for(session, state.signups),
         draft = clean_draft(session.draft_allocation, state.signups, rooms),
         spec = draft_spec(draft, rooms, Format.of(session)),
         {:ok, count} <- create.(session, spec) do
      record(session, draft_allocation: %{})
      {:ok, count}
    end
  end

  defp draft_spec(draft, rooms, %Format{} = format) do
    for room <- 1..rooms do
      %{
        "adjudicator_participant_id" => draft["#{room}:judge"],
        "teams" =>
          for side <- format.sides do
            Enum.reject(
              for(seat <- 1..format.seats, do: draft["#{room}:#{side}:#{seat}"]),
              &is_nil/1
            )
          end
      }
    end
  end

  defp require_draftable(%{stage: stage}) when stage in [:signup, :closed], do: :ok

  defp require_draftable(_session),
    do: {:error, :conflict, dgettext("errors", "The rooms are fixed once the spar runs.")}

  defp parse_slot(slot, rooms, %Format{} = format) when is_binary(slot) do
    seats = Enum.map(1..format.seats, &Integer.to_string/1)

    case String.split(slot, ":") do
      [room, "judge"] ->
        with {r, ""} when r in 1..rooms//1 <- Integer.parse(room), do: {:ok, r, "judge"}

      [room, side, n] ->
        with true <- side in format.sides and n in seats,
             {r, ""} when r in 1..rooms//1 <- Integer.parse(room),
             do: {:ok, r, side}

      _ ->
        :error
    end
    |> case do
      {:ok, _room, _side} = ok -> ok
      _ -> {:error, dgettext("errors", "That seat doesn't exist.")}
    end
  end

  defp parse_slot(_slot, _rooms, _format),
    do: {:error, dgettext("errors", "That seat doesn't exist.")}

  defp clean_draft(draft, signups, rooms) do
    signed = MapSet.new(signups, & &1["id"])

    for {key, pid} <- draft || %{},
        MapSet.member?(signed, pid),
        {room, _} <- [Integer.parse(key)],
        room in 1..rooms//1,
        into: %{} do
      {key, pid}
    end
  end

  defp save_draft(session, draft) do
    session
    |> Ecto.Changeset.change(draft_allocation: draft)
    |> Repo.update()
  end

  @doc """
  The allocator's automatic ROOM COUNT: a room seats its speakers and
  a judge (`Cab.Format.room_seats/1`: 9 in BP, 7 in Australs), so
  ceil(people / seats), minimum one. Registration carries no role, so
  the count follows everyone signed up; in BP 13 speakers + 1 judge =
  2 rooms. The only automatic part of allocation.
  """
  def room_count(signups, %Format{} = format \\ Format.default()) do
    seats = Format.room_seats(format)
    max(div(length(signups) + seats - 1, seats), 1)
  end

  @doc """
  The allocator's room count for this session: the head's own number
  when they set one (`set_draft_rooms/2`), else the automatic
  `room_count/1`.
  """
  def rooms_for(%Session{draft_rooms: rooms}, _signups) when is_integer(rooms), do: rooms

  def rooms_for(%Session{} = session, signups),
    do: room_count(present(signups), Format.of(session))

  @doc "Is this sign-up checked in (marked present by the head)?"
  def checked_in?(participant), do: participant["checked_in"] == true

  @doc """
  Who the draw is for: those checked in, once the head has checked
  anyone in; before that, everyone registered.
  """
  def present(signups) do
    case Enum.filter(signups, &checked_in?/1) do
      [] -> signups
      here -> here
    end
  end

  @doc """
  CHECK-IN: the head marks people present (or not) - one, the picked
  ones, or everyone - in the engine's own check-in, until the spar is
  finished. `:ok`, `{:error, :forbidden}` or the engine's refusal.
  """
  def check_in(%User{} = user, %Session{} = session, participant_ids, here?)
      when is_list(participant_ids) and is_boolean(here?) do
    club = session_club(session)

    result =
      with true <- Clubs.covers?(Clubs.role_for(club, user), :owner) || {:error, :forbidden},
           true <-
             is_nil(session.finished_at) ||
               {:error, :conflict,
                dgettext("errors", "This spar is finished, so its people stay on record.")},
           {:ok, actor} <- Clubs.club_actor(club),
           {:ok, _} <- mark_present(actor, session, participant_ids, here?) do
        :ok
      end

    notify(result, session)
  end

  defp mark_present(_actor, _session, [], _here?), do: {:ok, :none}

  defp mark_present(actor, session, [id], here?),
    do: EngineApi.check_in(actor, session.engine_event_id, id, here?)

  defp mark_present(actor, session, ids, here?),
    do: EngineApi.check_in_many(actor, session.engine_event_id, ids, here?)

  @doc """
  The head reopens sign-ups: only possible while `:closed` (no rooms
  yet). Returns `{:ok, session}` or `{:error, :conflict, message}`.
  """
  def reopen_signups(%Session{} = session) do
    result =
      with {:ok, state} <- state(session) do
        case state.stage do
          :closed ->
            session
            |> Ecto.Changeset.change(signups_closed_at: nil)
            |> Repo.update()

          _stage ->
            {:error, :conflict,
             dgettext("errors", "Registration can only reopen while it is closed.")}
        end
      end

    notify(result, session)
  end

  @doc """
  Registration: the user registers themselves for this session - no
  role; the head decides who judges and who speaks at allocation.
  Only while the session is `:signup` (409 gate once sign-ups close).
  Their engine counterpart is ensured lazily; the engine enforces one
  registration per user per event.
  """
  def signup(%User{} = user, %Session{} = session) do
    display_name = presence(user.name) || user.username

    result =
      with {:ok, state} <- state(session),
           :ok <- require_stage(state, :signup),
           {:ok, actor} <- actor_for(user) do
        EngineApi.add_participant(
          actor,
          session.engine_event_id,
          display_name,
          @signup_role,
          actor
        )
      end

    result |> count_signups(session, 1) |> notify(session)
  end

  @doc """
  The head seats a registered person who has not accepted yet: the
  engine participant carries their name but no user, and the engine
  returns a one-time claim token the person redeems when they accept
  (`Cab.Invitations`). Only while `:signup`. Returns the engine
  participant, `raw_claim_token` included.
  """
  def add_unclaimed(%User{} = head, %Session{} = session, display_name) do
    result =
      with {:ok, state} <- state(session),
           :ok <- require_stage(state, :signup),
           {:ok, head_actor} <- owner_actor(head, session_club(session)) do
        EngineApi.add_participant(
          head_actor,
          session.engine_event_id,
          display_name,
          @signup_role,
          nil
        )
      end

    result |> count_signups(session, 1) |> notify(session)
  end

  @doc """
  A guest registers through the shared URL or is added by name: an
  engine participant with no engine account behind it, made as the
  club head. Only while `:signup`. Returns the engine participant,
  `raw_claim_token` included - the guest's link keeps both.
  """
  def add_guest(%Session{} = session, display_name) do
    club = session_club(session)

    result =
      with {:ok, state} <- state(%{session | club: club}),
           :ok <- require_stage(state, :signup),
           {:ok, head_actor} <- Clubs.club_actor(club) do
        EngineApi.add_participant(
          head_actor,
          session.engine_event_id,
          display_name,
          @signup_role,
          nil
        )
      end

    result |> count_signups(session, 1) |> notify(session)
  end

  @doc """
  An invited person declines: off the waitlist their place goes like
  any removal; seated, the place stays (its scores are the session's
  record) but their name is overwritten. Runs as the club head.
  """
  def release_unclaimed(%Session{} = session, participant_id) do
    club = session_club(session)

    result =
      with {:ok, state} <- state(%{session | club: club}),
           {:ok, _participant} <- find_participant(state.signups, participant_id),
           {:ok, head_actor} <- Clubs.club_actor(club),
           {:ok, _} <-
             EngineApi.update_participant(head_actor, session.engine_event_id, participant_id, %{
               display_name: @removed_name
             }) do
        if MapSet.member?(seated_ids(state.rooms), participant_id) do
          :ok
        else
          with {:ok, _} <-
                 EngineApi.delete_participant(head_actor, session.engine_event_id, participant_id),
               do: count_signups(:ok, session, -1)
        end
      end

    notify(result, session)
  end

  @doc """
  The head signs an approved member up on their behalf (full-control
  doctrine). The registration is made as the head (privileged engine
  callers may register other users) but carries the member's engine
  user id, so the signup is indistinguishable from a self-signup.
  """
  def signup_for(%User{} = head, %Session{} = session, username) do
    club = session_club(session)

    result =
      with {:ok, state} <- state(session),
           :ok <- require_stage(state, :signup),
           {:ok, member} <- approved_member(club, username),
           {:ok, member_actor} <- actor_for(member),
           {:ok, head_actor} <- owner_actor(head, session_club(session)) do
        display_name = presence(member.name) || member.username

        EngineApi.add_participant(
          head_actor,
          session.engine_event_id,
          display_name,
          @signup_role,
          member_actor
        )
      end

    result |> count_signups(session, 1) |> notify(session)
  end

  defp approved_member(club, username) do
    with %User{} = user <- Accounts.get_user_by_username(username),
         true <- Clubs.covers?(Clubs.role_for(club, user), :member) do
      {:ok, user}
    else
      _ ->
        {:error,
         dgettext("errors", "%{name} is not a member of this club.",
           name: username || dgettext("errors", "That person")
         )}
    end
  end

  @doc """
  REMOVE - the one verb for taking a person out of a session: the head
  removes anyone, a person removes themselves. Only people on the
  waitlist go: everyone before rooms exist, afterwards whoever is not
  seated in a room (a seated person's scores are the session's
  record). Removal keeps no personal data: the engine row's name is
  overwritten before the engine archives it, and a guest's cab
  account and personal link are deleted. The engine calls run as the
  club head after the gateway authorises.
  """
  def remove_signup(%User{} = user, %Session{} = session, participant_id)
      when is_integer(participant_id) do
    club = session_club(session)

    result =
      with {:ok, state} <- state(%{session | club: club}),
           {:ok, participant} <- find_participant(state.signups, participant_id),
           :ok <- authorize_remove(participant, user, club),
           :ok <- require_waitlisted(state, participant),
           {:ok, head_actor} <- Clubs.club_actor(club),
           {:ok, _} <-
             EngineApi.update_participant(head_actor, session.engine_event_id, participant_id, %{
               display_name: @removed_name
             }),
           {:ok, _} <-
             EngineApi.delete_participant(head_actor, session.engine_event_id, participant_id) do
        Cab.Links.purge_guest(participant["id"])
        Cab.Invitations.forget_participant(session, participant_id)
        Cab.Registrations.forget_participant(session, participant_id)
        :ok
      end

    result |> count_signups(session, -1) |> notify(session)
  end

  @doc """
  Several removals at once: each id goes through `remove_signup/3`, so
  the rules are the single removal's. Everyone who can go goes; the
  rest come back with the reason they stay, in the order asked.
  """
  def remove_signups(%User{} = user, %Session{} = session, participant_ids)
      when is_list(participant_ids) do
    participant_ids
    |> Enum.uniq()
    |> Enum.reduce(%{removed: [], refused: []}, fn participant_id, acc ->
      case remove_signup(user, session, participant_id) do
        :ok -> %{acc | removed: [participant_id | acc.removed]}
        error -> %{acc | refused: [{participant_id, refusal(error)} | acc.refused]}
      end
    end)
    |> then(&%{removed: Enum.reverse(&1.removed), refused: Enum.reverse(&1.refused)})
  end

  defp refusal({:error, :conflict, message}) when is_binary(message), do: message
  defp refusal({:error, message}) when is_binary(message), do: message

  defp refusal({:error, :forbidden}),
    do: dgettext("errors", "Only the club head can remove other people.")

  defp refusal({:error, %{} = details}) when not is_struct(details),
    do: details |> Map.values() |> Enum.join(" ")

  defp refusal(_other), do: dgettext("errors", "Something went wrong, try again.")

  @doc "Participant ids seated in a room - as a speaker or the chair."
  def seated_ids(rooms) do
    for room <- rooms,
        seat <-
          Enum.flat_map(room["RoomTeams"] || [], &(&1["RoomSpeakers"] || [])) ++
            (room["RoomAdjudicators"] || []),
        id = get_in(seat, ["EventParticipant", "id"]) || seat["participant_id"],
        is_integer(id),
        into: MapSet.new(),
        do: id
  end

  defp require_waitlisted(%{stage: :done}, _participant),
    do:
      {:error, :conflict,
       dgettext("errors", "This spar is finished, so its people stay on record.")}

  defp require_waitlisted(%{rooms: rooms}, participant) do
    if MapSet.member?(seated_ids(rooms), participant["id"]),
      do:
        {:error, :conflict,
         dgettext(
           "errors",
           "%{name} is seated in a room. Only people still waiting can be removed.",
           name: participant["display_name"]
         )},
      else: :ok
  end

  defp find_participant(participants, participant_id) do
    case Enum.find(participants, &(&1["id"] == participant_id)) do
      nil -> {:error, dgettext("errors", "That person isn't in this spar.")}
      participant -> {:ok, participant}
    end
  end

  defp authorize_remove(participant, %User{} = user, club) do
    cond do
      Clubs.covers?(Clubs.role_for(club, user), :owner) -> :ok
      own_participant?(participant, user) -> :ok
      true -> {:error, :forbidden}
    end
  end

  @doc """
  The session as the pages and the JSON API see it, composed from
  engine state plus the gateway's registration window:
  `%{engine_event, round, signups, rooms, stage}` where stage is `:signup`
  (no rooms, sign-ups open), `:closed` (no rooms, sign-ups closed),
  `:running` (rooms made) or `:done` (event completed). Reads run as
  the club head's node user.
  """
  def state(%Session{} = session) do
    club = session_club(session)

    with {:ok, actor} <- Clubs.club_actor(club),
         [event_r, round_r, signups_r, rooms_r] <- state_reads(actor, session),
         {:ok, engine_event} <- event_r,
         {:ok, round} <- round_r,
         {:ok, signups} <- signups_r,
         {:ok, rooms} <- rooms_r do
      {:ok,
       %{
         engine_event: engine_event,
         round: round,
         signups: signups,
         rooms: rooms |> number_rooms() |> attach_preps(session),
         stage: stage(engine_event, rooms, session)
       }}
    end
  end

  # rooms carry their number inside the session ("no": 1, 2, ...) in
  # creation order; the engine id stays the room's address
  defp number_rooms(rooms) do
    rooms
    |> Enum.sort_by(& &1["id"])
    |> Enum.with_index(1)
    |> Enum.map(fn {room, no} -> Map.put(room, "no", no) end)
  end

  # each room's prep timer, when one runs: the engine keeps when prep
  # ends; the pages read it as "prep_until"
  defp attach_preps(rooms, _session) do
    Enum.map(rooms, fn
      %{"prep_ends_at" => ends_at} = room when is_binary(ends_at) ->
        Map.put(room, "prep_until", ends_at)

      room ->
        room
    end)
  end

  @doc "Sets when the room's prep ends in the engine; `nil` removes the timer."
  def set_prep_until(%Session{} = session, room_id, ends_at) do
    club = session_club(session)
    value = ends_at && ends_at |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    result =
      with {:ok, actor} <- Clubs.club_actor(club) do
        EngineApi.set_room_prep(actor, room_id, value)
      end

    notify(result, session)
  end

  # the four engine reads are independent once the round id is known
  # (stamped at open) - fan them out instead of paying their sum
  defp state_reads(actor, %Session{engine_round_id: round_id} = session)
       when is_integer(round_id) do
    fan_out([
      fn -> EngineApi.get_event(actor, session.engine_event_id) end,
      fn -> round_by_sequence(actor, session.engine_event_id, 1) end,
      fn -> EngineApi.list_participants(actor, session.engine_event_id) end,
      fn -> EngineApi.list_rooms(actor, round_id) end
    ])
  end

  # legacy row without the stamp: the rooms read waits for the round
  defp state_reads(actor, %Session{} = session) do
    [event_r, round_r, signups_r] =
      fan_out([
        fn -> EngineApi.get_event(actor, session.engine_event_id) end,
        fn -> round_by_sequence(actor, session.engine_event_id, 1) end,
        fn -> EngineApi.list_participants(actor, session.engine_event_id) end
      ])

    rooms_r = with {:ok, round} <- round_r, do: EngineApi.list_rooms(actor, round["id"])
    [event_r, round_r, signups_r, rooms_r]
  end

  defp fan_out(funs) do
    funs
    |> Task.async_stream(& &1.(), timeout: 30_000, ordered: true)
    |> Enum.map(fn {:ok, result} -> result end)
  end

  # most flows only need the round's id - the stamp answers without
  # an engine call; legacy rows fall back to the lookup
  defp session_round_id(_actor, %Session{engine_round_id: id}) when is_integer(id), do: {:ok, id}

  defp session_round_id(actor, %Session{} = session) do
    with {:ok, round} <- round_by_sequence(actor, session.engine_event_id, 1),
         do: {:ok, round["id"]}
  end

  defp stage(%{"status" => "completed"}, _rooms, _session), do: :done
  defp stage(_engine_event, [], %Session{signups_closed_at: nil}), do: :signup
  defp stage(_engine_event, [], %Session{}), do: :closed
  defp stage(_engine_event, _rooms, _session), do: :running

  # the lifecycle gates: sign-ups while :signup, composition while
  # :closed - anything else is a 409 for the API, a flash for HTML
  defp require_stage(%{stage: stage}, stage), do: :ok

  defp require_stage(_session, :signup),
    do: {:error, :conflict, dgettext("errors", "Registration is not open.")}

  defp require_stage(_session, :closed),
    do: {:error, :conflict, dgettext("errors", "Rooms are made after registration closes.")}

  @doc """
  EXPLICIT room composition: the head says who goes where.
  `rooms_spec` is a list of
  `%{"adjudicator_participant_id" => id, "teams" => [[pid, ...] x teams]}`
  (atom keys and integer-strings accepted) - a team short of the
  format's seats is a declared iron. Only while `:closed`. People are ALWAYS placed by
  the head; cab never pairs anyone automatically. Validated
  against the signups: every pid a signed-up speaker placed at most
  once, every judge a signed-up judge chairing at most one room,
  the format's teams per room (`Cab.Format`), each of one speaker up
  to its seats.
  Returns `{:ok, rooms_created}`, `{:error, :conflict, message}` or a
  changeset-style `{:error, %{rooms: message}}`.
  """
  def make_rooms(%User{} = head, %Session{} = session, rooms_spec) do
    result =
      with {:ok, state} <- state(session),
           :ok <- require_stage(state, :closed),
           {:ok, rooms} <- parse_composition(rooms_spec, state.signups, Format.of(session)),
           {:ok, actor} <- owner_actor(head, session_club(session)),
           :ok <- assign_roles(actor, session, state.signups, rooms),
           {:ok, count} <- create_composition(actor, state, rooms, Format.of(session)) do
        record(session,
          started_at: DateTime.utc_now(:second),
          rooms_count: count,
          room_ids: created_room_ids(actor, state.round)
        )

        {:ok, count}
      end

    notify(result, session)
  end

  # the drag decides roles: chairs become adjudicators, everyone in a
  # team a speaker - only rows whose engine role differs are written
  defp assign_roles(actor, session, signups, rooms) do
    wanted =
      Map.merge(
        Map.new(Enum.flat_map(rooms, &List.flatten(&1.teams)), &{&1, "speaker"}),
        Map.new(rooms, &{&1.adjudicator_participant_id, "adjudicator"})
      )

    signups
    |> Enum.filter(fn p -> wanted[p["id"]] && wanted[p["id"]] != p["role"] end)
    |> Enum.reduce_while(:ok, fn p, :ok ->
      case EngineApi.update_participant(actor, session.engine_event_id, p["id"], %{
             role: wanted[p["id"]]
           }) do
        {:ok, _} -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  # one rooms read right after creating them: short links resolve room
  # numbers from the recorded ids, never asking the engine again
  defp created_room_ids(actor, %{"id" => round_id}) do
    case EngineApi.list_rooms(actor, round_id) do
      {:ok, rooms} -> rooms |> Enum.map(& &1["id"]) |> Enum.sort()
      _ -> []
    end
  end

  defp created_room_ids(_actor, _round), do: []

  defp create_composition(actor, state, rooms, format) do
    by_id = Map.new(state.signups, &{&1["id"], &1})

    specs =
      rooms
      |> Enum.flat_map(& &1.teams)
      |> Enum.map(fn pids ->
        %{
          name: Enum.map_join(pids, " & ", &first_name(by_id[&1]["display_name"])),
          participant_ids: pids
        }
      end)

    judges = Enum.map(rooms, &by_id[&1.adjudicator_participant_id])
    create_session_rooms(actor, state.round, dedupe_names(specs), judges, format)
  end

  defp parse_composition(rooms_spec, participants, format)
       when is_list(rooms_spec) and rooms_spec != [] do
    signed_ids = MapSet.new(participants, & &1["id"])

    with {:ok, rooms} <-
           Enum.reduce_while(rooms_spec, {:ok, []}, &parse_room(&1, &2, format)) do
      rooms = Enum.reverse(rooms)
      judges = Enum.map(rooms, & &1.adjudicator_participant_id)
      pids = Enum.flat_map(rooms, fn room -> List.flatten(room.teams) end)

      cond do
        Enum.any?(judges ++ pids, &(not MapSet.member?(signed_ids, &1))) ->
          {:error, %{rooms: dgettext("errors", "Someone placed in a room isn't in this spar.")}}

        judges ++ pids != Enum.uniq(judges ++ pids) ->
          {:error, %{rooms: dgettext("errors", "Someone is placed in two seats.")}}

        true ->
          {:ok, rooms}
      end
    end
  end

  defp parse_composition(_rooms_spec, _participants, _format),
    do: {:error, %{rooms: dgettext("errors", "Rooms must be a non-empty list of room objects.")}}

  defp parse_room(%{} = room, {:ok, acc}, format) do
    judge = composition_int(composition_field(room, :adjudicator_participant_id))

    teams =
      room
      |> composition_field(:teams)
      |> List.wrap()
      |> Enum.map(fn
        team when is_list(team) -> Enum.map(team, &composition_int/1)
        _other -> [nil]
      end)

    cond do
      not is_integer(judge) ->
        {:halt, {:error, %{rooms: dgettext("errors", "Every room needs an adjudicator.")}}}

      length(teams) != Format.teams(format) or
          Enum.any?(teams, fn team ->
            length(team) not in 1..format.seats or
                Enum.any?(team, &(not is_integer(&1)))
          end) ->
        {:halt,
         {:error,
          %{
            rooms:
              dgettext(
                "errors",
                "Every room needs %{count} teams of one to %{seats} speakers (a team short of speakers has an iron).",
                count: Format.teams(format),
                seats: format.seats
              )
          }}}

      true ->
        {:cont, {:ok, [%{adjudicator_participant_id: judge, teams: teams} | acc]}}
    end
  end

  defp parse_room(_room, _acc, _format),
    do: {:halt, {:error, %{rooms: dgettext("errors", "Every room must be an object.")}}}

  defp composition_field(room, key) do
    case Map.fetch(room, key) do
      {:ok, value} -> value
      :error -> Map.get(room, to_string(key))
    end
  end

  defp composition_int(value) when is_integer(value), do: value

  defp composition_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, ""} -> int
      _ -> nil
    end
  end

  defp composition_int(_value), do: nil

  defp first_name(nil), do: "?"
  defp first_name(display_name), do: display_name |> String.split() |> hd()

  # team names are unique per engine event - suffix repeats
  defp dedupe_names(specs) do
    {specs, _seen} =
      Enum.map_reduce(specs, %{}, fn spec, seen ->
        count = Map.get(seen, spec.name, 0)
        name = if count == 0, do: spec.name, else: "#{spec.name} #{count + 1}"
        {%{spec | name: name}, Map.put(seen, spec.name, count + 1)}
      end)

    specs
  end

  # Rooms are created motion-less: each room's judge sets their own
  # motion afterwards via set_room_motion/5. Teams go in INLINE as
  # temporary teams (the engine purges them with the room on
  # delete_rooms/2 and they never lock speakers) - the
  # delete-and-recompose loop depends on it.
  defp create_session_rooms(actor, round, team_specs, judges, format) do
    with {:ok, format_id} <- EngineApi.format_id(actor, format.code) do
      create_format_rooms(actor, round, team_specs, judges, format, format_id)
    end
  end

  defp create_format_rooms(actor, round, team_specs, judges, format, format_id) do
    team_specs
    |> Enum.chunk_every(Format.teams(format))
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, 0}, fn {chunk, index}, {:ok, count} ->
      slots =
        chunk
        |> Enum.with_index(1)
        |> Enum.map(fn {spec, position} -> Map.put(spec, :position, position) end)

      chair = Enum.at(judges, index)

      case EngineApi.create_room(
             actor,
             round["id"],
             slots,
             [%{participant_id: chair["id"], role: "chair"}],
             format_id: format_id
           ) do
        {:ok, _} -> {:cont, {:ok, count + 1}}
        {:error, message} -> {:halt, {:error, message}}
      end
    end)
  end

  @doc """
  Deletes the session's rooms so the head can recompose: only
  possible while every room is still `pending` (the engine refuses
  judging/completed/confirmed rooms); the inline temporary teams go
  with their rooms, freeing the speakers for the next pairing.
  Returns `{:ok, rooms_deleted}`.
  """
  def delete_rooms(%User{} = head, %Session{} = session) do
    result =
      with {:ok, actor} <- owner_actor(head, session_club(session)),
           {:ok, round_id} <- session_round_id(actor, session),
           {:ok, rooms} <- EngineApi.list_rooms(actor, round_id) do
        cond do
          rooms == [] ->
            {:error, dgettext("errors", "This spar has no rooms to delete.")}

          Enum.any?(rooms, &(&1["status"] != "pending")) ->
            {:error, dgettext("errors", "Rooms can only be deleted before any ballot is in.")}

          true ->
            with {:ok, count} <-
                   Enum.reduce_while(rooms, {:ok, 0}, fn room, {:ok, count} ->
                     case EngineApi.delete_room(actor, room["id"]) do
                       {:ok, _} -> {:cont, {:ok, count + 1}}
                       {:error, message} -> {:halt, {:error, message}}
                     end
                   end) do
              record(session, started_at: nil, rooms_count: 0, room_ids: [])
              {:ok, count}
            end
        end
      end

    notify(result, session)
  end

  @doc """
  Deletes (cancels) a session nobody signed up for: the engine event
  is archived (soft delete - owner-only) and the gateway row removed,
  so the club is back to "no session". Only while the session has no
  sign-ups, no rooms and so no ballots (`deletable?/1`); otherwise, and
  for a finished session (the club's history), `{:error, :conflict,
  message}`.
  """
  def cancel(%User{} = head, %Session{} = session) do
    result =
      with :ok <- require_unfinished(session),
           {:ok, state} <- state(session),
           :ok <- require_deletable(state),
           {:ok, actor} <- owner_actor(head, session_club(session)),
           {:ok, _} <- EngineApi.delete_event(actor, session.engine_event_id) do
        Repo.delete(session)
      end

    notify(result, session)
  end

  # a finished session is the club's history: it stays
  defp require_unfinished(%Session{finished_at: %DateTime{}}),
    do: {:error, :conflict, dgettext("errors", "A finished spar cannot be cancelled.")}

  defp require_unfinished(_session), do: :ok

  @doc "Can the head delete this session - nobody signed up, no rooms, not finished?"
  def deletable?(state), do: deletion_refusal(state) == nil

  @doc """
  Why the head cannot delete the session (`state/1`), in words, or nil
  when they can: a finished session stays as the club's history, and
  a session with rooms (so maybe ballots) or sign-ups stays too.
  """
  def deletion_refusal(%{stage: :done}),
    do: dgettext("errors", "A finished spar cannot be cancelled.")

  def deletion_refusal(%{rooms: [_ | _]}),
    do:
      dgettext(
        "errors",
        "This spar has rooms, so it cannot be deleted. Only a spar nobody signed up for can be."
      )

  def deletion_refusal(%{signups: [_ | _]}),
    do:
      dgettext(
        "errors",
        "People signed up for this spar, so it cannot be deleted. Only a spar nobody signed up for can be."
      )

  def deletion_refusal(_state), do: nil

  defp require_deletable(state) do
    case deletion_refusal(state) do
      nil -> :ok
      message -> {:error, :conflict, message}
    end
  end

  @doc """
  The room's judge sets that room's motion (per-room motions - rooms
  of one session may debate different ones). Chair-guarded by the
  engine, with owner/organiser fall-through for the head.
  """
  def set_room_motion(%User{} = user, %Session{} = session, room_id, motion_text, attrs \\ %{}) do
    result =
      with {:ok, motion_text, attrs} <- clean_motion(motion_text, attrs),
           {:ok, actor} <- acting_for(user, session, room_id) do
        EngineApi.set_room_motion(actor, room_id, motion_text, attrs)
      end

    notify(result, session)
  end

  @doc """
  A motion as typed, checked: `{:ok, motion_text, attrs}` with the
  text trimmed (required, at most #{@motion_max} characters) and the
  given `infoslide` (#{@infoslide_max}, newlines kept) and `keyword`
  (#{@keyword_max}) trimmed, nil when blank; or `{:error, message}`.
  """
  def clean_motion(motion_text, attrs) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)

    with {:ok, text} <-
           Cab.Text.check(motion_text,
             required: true,
             max: @motion_max,
             message: dgettext("errors", "Type the motion.")
           ),
         {:ok, infoslide} <-
           Cab.Text.check(attrs["infoslide"], max: @infoslide_max, multiline: true),
         {:ok, keyword} <- Cab.Text.check(attrs["keyword"], max: @keyword_max) do
      cleaned =
        %{"infoslide" => infoslide, "keyword" => keyword}
        |> Map.take(Map.keys(attrs))
        |> Map.new(fn {key, value} -> {String.to_existing_atom(key), value} end)

      {:ok, text, cleaned}
    end
  end

  @doc """
  Submits a room's scored ballot in the session's format
  (`Cab.Format`): every seat's score - two per team in og/oo/cg/co
  order in BP, three per team (gov, opp) in Australs - team ranks
  DERIVE from team totals (winner = rank 1, the judge never picks
  places), tied team totals rejected: the teams need a strict order.

  `scores` is a list of entries, the format's seats per team
  `position` 1..teams, each `%{position, speaker_participant_id, iron,
  score}`: the participant id comes from the ballot's who-spoke
  dropdown, `iron` marks a stand-in covering a teammate's speech (the
  same participant more than once), and scores are whole points in
  the format's range (50-100 in both).

  Only the room's chair (the signed-up judge) or the club head may
  submit - `{:error, :forbidden}` otherwise. The ballot goes in as
  the acting user (the engine's chair guard with owner fall-through
  applies) and is then confirmed as the club head, since confirm is
  owner/organiser-only in the frozen engine.

  Returns `:ok`, `{:error, :forbidden}`, a changeset-style
  `{:error, %{scores: message}}` for invalid entries or tied totals,
  or `{:error, message}`.
  """
  def submit_ballot(%User{} = user, %Session{} = session, room_id, scores) do
    club = session_club(session)
    format = Format.of(session)

    result =
      with {:ok, entries} <- parse_ballot_entries(scores, format),
           {:ok, actor} <- ballot_actor(user, club),
           {:ok, head_actor} <- Clubs.club_actor(club),
           {:ok, round_id} <- session_round_id(actor, session),
           {:ok, rooms} <- EngineApi.list_rooms(actor, round_id),
           {:ok, room} <- find_room(rooms, room_id),
           :ok <- authorize_ballot(room, user, club),
           :ok <- require_motion(room),
           {:ok, rankings, speaker_scores} <- ballot_payload(room, entries, format),
           {:ok, _} <- maybe_unconfirm(head_actor, room),
           {:ok, _} <- EngineApi.submit_scores(actor, room["id"], rankings, speaker_scores),
           {:ok, _} <- EngineApi.confirm_room(head_actor, room["id"]) do
        :ok
      end

    notify(result, session)
  end

  # editing a confirmed ballot: the lock/unlock dance is internal -
  # the head just edits, cab unconfirms, the resubmission atomically
  # replaces the ballot (never wiped) and it re-confirms right after
  defp maybe_unconfirm(head_actor, %{"id" => id, "status" => "confirmed"}),
    do: EngineApi.unconfirm_room(head_actor, id)

  defp maybe_unconfirm(_head_actor, _room), do: {:ok, :open}

  @doc "Has this room's motion been published? Ballots open only then."
  def motion?(room), do: is_map(room["Motion"])

  defp require_motion(room) do
    if motion?(room),
      do: :ok,
      else: {:error, dgettext("errors", "Publish the room's motion first.")}
  end

  @doc "Is this user the room's chair (the signed-up judge)?"
  def room_chair?(room, %User{} = user) do
    Enum.any?(room["RoomAdjudicators"] || [], fn adj ->
      adj["role"] == "chair" and own_participant?(adj["EventParticipant"] || %{}, user)
    end)
  end

  def room_chair?(_room, _user), do: false

  # a confirmed ballot is the head's to edit; otherwise chair or head
  defp authorize_ballot(%{"status" => "confirmed"}, %User{} = user, club) do
    if Clubs.covers?(Clubs.role_for(club, user), :owner),
      do: :ok,
      else: {:error, :forbidden}
  end

  defp authorize_ballot(room, %User{} = user, club) do
    cond do
      room_chair?(room, user) -> :ok
      Clubs.covers?(Clubs.role_for(club, user), :owner) -> :ok
      true -> {:error, :forbidden}
    end
  end

  defp find_room(rooms, room_id) do
    case Enum.find(rooms, &(&1["id"] == room_id)) do
      nil -> {:error, dgettext("errors", "That room is not part of this spar.")}
      room -> {:ok, room}
    end
  end

  # ---------------------------------------------------------------
  # Ballot payload (ranks derive from totals; no tied team totals)
  # ---------------------------------------------------------------

  defp parse_ballot_entries(scores, format) when is_list(scores) do
    parsed = Enum.map(scores, &parse_ballot_entry(&1, format))

    case Enum.find(parsed, &match?({:error, _}, &1)) do
      {:error, message} ->
        {:error, %{scores: message}}

      nil ->
        entries = Enum.map(parsed, fn {:ok, entry} -> entry end)
        counts = Enum.frequencies_by(entries, & &1.position)

        if map_size(counts) == Format.teams(format) and
             Enum.all?(counts, fn {_pos, n} -> n == format.seats end) do
          {:ok, entries}
        else
          {:error,
           %{
             scores:
               dgettext(
                 "errors",
                 "A full ballot is %{count} scores: %{seats} for each team position 1 to %{teams}.",
                 count: Format.speeches(format),
                 seats: format.seats,
                 teams: Format.teams(format)
               )
           }}
        end
    end
  end

  defp parse_ballot_entries(_scores, format),
    do:
      {:error,
       %{
         scores:
           dgettext("errors", "Scores must be a list of %{count} entries.",
             count: Format.speeches(format)
           )
       }}

  defp parse_ballot_entry(%{} = entry, format) do
    position = ballot_field(entry, :position)
    speaker = ballot_field(entry, :speaker_participant_id)
    score = ballot_field(entry, :score)

    cond do
      position not in 1..Format.teams(format)//1 ->
        {:error,
         dgettext("errors", "Position must be 1 to %{teams}.", teams: Format.teams(format))}

      not is_integer(speaker) ->
        {:error, dgettext("errors", "Every score needs a speaker_participant_id.")}

      not Format.valid_score?(format, score) ->
        {:error,
         dgettext("errors", "Scores are whole points from %{min} to %{max}.",
           min: format.score_min,
           max: format.score_max
         )}

      true ->
        {:ok,
         %{
           position: position,
           speaker_participant_id: speaker,
           iron: ballot_field(entry, :iron) == true,
           score: score / 1
         }}
    end
  end

  defp parse_ballot_entry(_entry, _format),
    do: {:error, dgettext("errors", "Every score must be an object.")}

  defp ballot_field(entry, key) do
    case Map.fetch(entry, key) do
      {:ok, value} -> value
      :error -> Map.get(entry, to_string(key))
    end
  end

  defp ballot_payload(room, entries, format) do
    room_teams = Enum.sort_by(room["RoomTeams"] || [], & &1["position"])
    by_position = Enum.group_by(entries, & &1.position)

    with :ok <- full_room(room_teams, format),
         {:ok, team_scores} <- assign_speaker_scores(room_teams, by_position) do
      totals =
        Enum.map(team_scores, fn {rt, scores} ->
          {rt, scores |> Enum.map(& &1.score) |> Enum.sum()}
        end)

      tied =
        totals
        |> Enum.frequencies_by(fn {_rt, total} -> total end)
        |> Enum.filter(fn {_total, count} -> count > 1 end)
        |> Enum.map(fn {total, _count} -> total end)

      if tied == [] do
        rankings =
          totals
          |> Enum.sort_by(fn {rt, total} -> {-total, rt["position"]} end)
          |> Enum.with_index(1)
          |> Enum.map(fn {{rt, _total}, rank} -> %{room_team_id: rt["id"], rank: rank} end)

        {:ok, rankings, Enum.flat_map(team_scores, fn {_rt, scores} -> scores end)}
      else
        {:error,
         %{
           scores:
             dgettext(
               "errors",
               "Two teams share the total %{totals}. Teams can't tie, so adjust the scores.",
               totals: Enum.map_join(tied, ", ", &format_total/1)
             )
         }}
      end
    end
  end

  defp full_room(room_teams, format) do
    if length(room_teams) == Format.teams(format), do: :ok, else: not_the_draw()
  end

  defp not_the_draw,
    do: {:error, dgettext("errors", "This ballot doesn't match the room's draw.")}

  defp assign_speaker_scores(room_teams, by_position) do
    Enum.reduce_while(room_teams, {:ok, []}, fn rt, {:ok, acc} ->
      case team_speaker_scores(rt, Map.get(by_position, rt["position"], [])) do
        {:ok, scores} -> {:cont, {:ok, acc ++ [{rt, scores}]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  # Maps a team's two entries onto its two engine room-speaker slots:
  # by participant id where possible, iron rows (same speaker twice)
  # fall onto the teammate's remaining slot.
  defp team_speaker_scores(rt, entries) do
    slots = rt["RoomSpeakers"] || []
    team_pids = Enum.map(slots, &get_in(&1, ["EventParticipant", "id"]))

    cond do
      length(slots) != length(entries) ->
        {:error, %{scores: dgettext("errors", "This ballot doesn't match the room's draw.")}}

      Enum.any?(entries, &(&1.speaker_participant_id not in team_pids)) ->
        {:error,
         %{
           scores: dgettext("errors", "This ballot doesn't match the room's draw.")
         }}

      true ->
        # an iron's speech marked on the ballot stays out of the speaker
        # tab (the engine's is_iron); one per iron team, none elsewhere
        iron_team? = length(Enum.uniq(team_pids)) < length(team_pids)
        marked = if iron_team?, do: Enum.find_index(entries, & &1.iron)

        {scores, _free} =
          entries
          |> Enum.with_index()
          |> Enum.reduce({[], slots}, fn {entry, index}, {acc, free} ->
            {slot, free} = take_slot(free, entry.speaker_participant_id)
            score = %{room_speaker_id: slot["id"], score: entry.score}

            # the speech went to a teammate's drawn seat: name who gave it,
            # so the absent teammate is not credited
            score =
              if get_in(slot, ["EventParticipant", "id"]) == entry.speaker_participant_id,
                do: score,
                else: Map.put(score, :participant_id, entry.speaker_participant_id)

            score = if index == marked, do: Map.put(score, :is_iron, true), else: score
            {[score | acc], free}
          end)

        {:ok, Enum.reverse(scores)}
    end
  end

  defp take_slot(free, participant_id) do
    case Enum.split_with(free, &(get_in(&1, ["EventParticipant", "id"]) == participant_id)) do
      {[slot | same], others} -> {slot, same ++ others}
      {[], [slot | others]} -> {slot, others}
    end
  end

  defp format_total(total) when is_float(total) do
    if total == Float.round(total), do: "#{trunc(total)}", else: "#{total}"
  end

  defp format_total(total), do: "#{total}"

  @doc """
  Closes the session: round and event completed; results land in club
  history.
  """
  def finish(%User{} = head, %Session{} = session) do
    result =
      with {:ok, actor} <- owner_actor(head, session_club(session)),
           {:ok, state} <- state(session),
           {:ok, _} <- EngineApi.update_round(actor, state.round["id"], %{status: "completed"}),
           {:ok, _} <-
             EngineApi.update_event(actor, session.engine_event_id, %{status: "completed"}) do
        record(session,
          finished_at: DateTime.utc_now(:second),
          winner_name: winner_from_rooms(state.rooms),
          winner_user_ids: winner_user_ids(state)
        )

        :ok
      end

    notify(result, session)
  end

  @doc """
  REOPENS a finished session: the engine's event runs again and cab
  forgets that it finished and who won - every ballot and result
  stays, so a ballot can be edited and the session finished again
  (which records the winners anew). The engine keeps its round
  completed, so a reopened session takes no new rooms. Head only (the
  owner routes); `{:error, :conflict, message}` unless finished.
  """
  def reopen_session(%User{} = head, %Session{} = session) do
    result =
      with {:ok, actor} <- owner_actor(head, session_club(session)),
           {:ok, state} <- state(session),
           :ok <- require_finished(state),
           {:ok, _} <-
             EngineApi.update_event(actor, session.engine_event_id, %{status: "in_progress"}) do
        record(session, finished_at: nil, winner_name: nil, winner_user_ids: [])
        :ok
      end

    notify(result, session)
  end

  defp require_finished(%{stage: :done}), do: :ok

  defp require_finished(_state),
    do: {:error, :conflict, dgettext("errors", "Only a finished spar can be reopened.")}

  @doc """
  A guest's place claimed after the session finished: if that place
  was on a winning team, the account that claimed it is credited with
  the win (the winners were recorded when the guest had no account).
  """
  def credit_claimed_win(
        %Session{finished_at: %DateTime{}} = session,
        participant_id,
        node_user_id
      )
      when is_integer(node_user_id) do
    with {:ok, state} <- state(session),
         true <- won_by?(state.rooms, participant_id),
         false <- node_user_id in session.winner_user_ids do
      record(session, winner_user_ids: session.winner_user_ids ++ [node_user_id])
    end

    :ok
  end

  def credit_claimed_win(_session, _participant_id, _node_user_id), do: :ok

  defp won_by?(rooms, participant_id) do
    rooms
    |> Enum.filter(&(&1["status"] in ["completed", "confirmed"]))
    |> Enum.flat_map(&(&1["RoomTeams"] || []))
    |> Enum.filter(&(&1["rank"] == 1))
    |> Enum.flat_map(&(&1["RoomSpeakers"] || []))
    |> Enum.any?(&(get_in(&1, ["EventParticipant", "id"]) == participant_id))
  end

  # the winning team's members as gateway-visible engine user ids -
  # copied once at finish so history never re-walks the rooms
  defp winner_user_ids(%{rooms: rooms, signups: signups}) do
    user_of = Map.new(signups, &{&1["id"], &1["user_id"]})

    rooms
    |> Enum.filter(&(&1["status"] in ["completed", "confirmed"]))
    |> Enum.flat_map(&(&1["RoomTeams"] || []))
    |> Enum.filter(&(&1["rank"] == 1))
    |> Enum.flat_map(&(&1["RoomSpeakers"] || []))
    |> Enum.map(&user_of[get_in(&1, ["EventParticipant", "id"])])
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
  end

  # writes a lifecycle fact onto the session row - unconditionally: the
  # struct in hand may be stale, so a changeset diff could skip it
  defp record(%Session{id: id}, changes) do
    from(s in Session, where: s.id == ^id)
    |> Repo.update_all(set: Keyword.put(changes, :updated_at, DateTime.utc_now(:second)))
  end

  @doc """
  One-off backfill for rows that predate the lifecycle columns: reads
  the engine once and records name, start, room count, finish and the
  winner. Idempotent. Returns `:ok` or `{:error, message}`.
  """
  def backfill(%Session{} = session) do
    with {:ok, state} <- state(session) do
      done? = state.engine_event["status"] == "completed"

      record(session,
        name: state.engine_event["name"],
        rooms_count: length(state.rooms),
        signups_count: length(state.signups),
        started_at:
          if(state.rooms != [], do: session.started_at || session.updated_at, else: nil),
        finished_at: if(done?, do: session.finished_at || session.updated_at, else: nil),
        winner_name: if(done?, do: winner_from_rooms(state.rooms), else: nil),
        winner_user_ids: if(done?, do: winner_user_ids(state), else: [])
      )

      :ok
    end
  end

  @doc """
  The session's stage from cab's own records - for lists and
  overviews, no engine call. Detail pages use `state/1`, which reads
  the engine and is authoritative.
  """
  def stage_of(%Session{finished_at: %DateTime{}}), do: :done
  def stage_of(%Session{started_at: %DateTime{}}), do: :running
  def stage_of(%Session{signups_closed_at: %DateTime{}}), do: :closed
  def stage_of(%Session{}), do: :signup

  @doc """
  The club's unfinished session, or nil: a running one first, else the
  nearest scheduled date (unscheduled last, newest first).
  """
  def current_for_club(%Club{} = club) do
    Repo.one(
      from s in Session,
        where: s.club_id == ^club.id and is_nil(s.finished_at),
        order_by: [
          asc: is_nil(s.started_at),
          asc_nulls_last: s.scheduled_at,
          desc: s.id
        ],
        limit: 1
    )
  end

  @doc """
  Each club's unfinished session and its stage, as
  %{club_id => {session, stage, rooms}} - cab's own records, no engine
  call; a club with no unfinished session maps to nil.
  """
  def next_by_club(clubs) do
    for club <- clubs, into: %{} do
      case current_for_club(club) do
        %Session{} = session -> {club.id, {session, stage_of(session), session.rooms_count}}
        nil -> {club.id, nil}
      end
    end
  end

  # ---------------------------------------------------------------
  # Engine helpers
  # ---------------------------------------------------------------

  def round_by_sequence(actor, engine_event_id, sequence) do
    with {:ok, rounds} <- EngineApi.list_rounds(actor, engine_event_id) do
      case Enum.find(rounds, &(&1["sequence"] == sequence)) do
        nil -> {:error, dgettext("errors", "Something went wrong, try again.")}
        round -> {:ok, round}
      end
    end
  end

  @doc """
  Each room's winners, in room order: `[{room, names}]` - the people of
  the rank-1 side of every completed or confirmed ballot ("A & B");
  team names stay internal.
  """
  def winners_by_room(rooms) do
    for room <- Enum.sort_by(rooms, &(&1["no"] || &1["id"])),
        room["status"] in ["completed", "confirmed"],
        team = Enum.find(room["RoomTeams"] || [], &(&1["rank"] == 1)),
        do: {room, winning_people(team)}
  end

  # the side's people; the team's name only when the engine names none
  defp winning_people(room_team) do
    (room_team["RoomSpeakers"] || [])
    |> Enum.map(&get_in(&1, ["EventParticipant", "display_name"]))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> case do
      [] -> get_in(room_team, ["Team", "name"])
      names -> Enum.join(names, " & ")
    end
  end

  @doc """
  The session's winners in one line: the people for one room,
  "A & B (R1), C & D (R2)" for several, or `nil` while no ballot is in.
  """
  def winner_from_rooms(rooms) do
    case winners_by_room(rooms) do
      [] ->
        nil

      [{_room, name}] ->
        name

      several ->
        Enum.map_join(several, ", ", fn {room, name} ->
          "#{name} (R#{room["no"] || room["id"]})"
        end)
    end
  end

  @doc """
  The user's past participations, newest first - ONE engine call
  (`GET /users/history`, self-scoped) mapped onto cab's session rows:
  `%{date, club, club_uuid, session_uuid, role, won}`. `won` reads the
  winner recorded at finish; judges never "win". Sessions cab does
  not know (foreign events) are dropped.
  """
  def user_history(%User{node_user_id: node_user_id} = user) when is_integer(node_user_id) do
    with {:ok, actor} <- actor_for(user),
         {:ok, data} <- EngineApi.user_history(actor) do
      by_engine_event =
        Enum.flat_map([{"adjudicator", "as_adjudicator"}, {"speaker", "as_player"}], fn {role,
                                                                                         key} ->
          for engine_event <- data[key] || [], do: {engine_event["id"], role}
        end)

      sessions =
        Repo.all(
          from s in Session,
            where: s.engine_event_id in ^Enum.map(by_engine_event, &elem(&1, 0)),
            preload: :club
        )
        |> Map.new(&{&1.engine_event_id, &1})

      for {engine_event_id, role} <- by_engine_event,
          session = sessions[engine_event_id],
          session != nil do
        %{
          date: session.finished_at || session.inserted_at,
          club: session.club.name,
          club_uuid: session.club.uuid,
          session_uuid: session.uuid,
          role: role,
          won: role == "speaker" and node_user_id in session.winner_user_ids
        }
      end
      |> Enum.sort_by(& &1.date, {:desc, DateTime})
    else
      _ -> []
    end
  end

  def user_history(%User{}), do: []

  @doc """
  The user's upcoming signups ACROSS CLUBS (the cabinet's schedule):
  the engine's self-scoped schedule read mapped back onto gateway
  sessions - `%{session, club, role}` rows, soonest first. Sessions
  the gateway does not know (foreign events) are dropped. A guest's
  are the sessions of their live personal links.
  """
  def user_schedule(%User{node_user_id: node_user_id} = user) when is_integer(node_user_id) do
    with {:ok, actor} <- actor_for(user),
         {:ok, data} <- EngineApi.user_schedule(actor) do
      by_role =
        Enum.flat_map([{"adjudicator", "as_adjudicator"}, {"speaker", "as_player"}], fn {role,
                                                                                         key} ->
          for engine_event <- data[key] || [], do: {engine_event["id"], role}
        end)

      sessions =
        Repo.all(
          from s in Session,
            where: s.engine_event_id in ^Enum.map(by_role, &elem(&1, 0)),
            preload: :club
        )

      by_engine_event = Map.new(sessions, &{&1.engine_event_id, &1})

      for {engine_event_id, role} <- by_role,
          session = by_engine_event[engine_event_id],
          session != nil do
        %{session: session, club: session.club, role: role}
      end
      |> Enum.sort_by(&(&1.session.scheduled_at || &1.session.inserted_at), DateTime)
    else
      _ -> []
    end
  end

  # a guest has no engine account: their sessions are their live links
  def user_schedule(%User{} = user) do
    for link <- Cab.Links.active_for_user(user), link.session != nil do
      %{session: link.session, club: link.session.club, role: "guest"}
    end
    |> Enum.sort_by(&(&1.session.scheduled_at || &1.session.inserted_at), DateTime)
  end

  @doc """
  Where the user sits now: every running session (started, not
  finished) they are in, its rooms read once - one
  `%{session, club, state, room, role, room_team, participant_ids}`
  per seat, `role` `:chair` (they adjudicate the room) or `:speaker`
  (in `room_team`), `participant_ids` the user's engine places in the
  session. The rooms read names speakers without their accounts, so
  the user's places come from the sign-ups. My page's Now.
  """
  def user_seats(%User{} = user) do
    for %{session: session, club: club} <- Enum.uniq_by(user_schedule(user), & &1.session.id),
        session.started_at != nil and is_nil(session.finished_at),
        session = %{session | club: club},
        {:ok, state} <- [state(session)],
        mine = for(p <- state.signups, own_participant?(p, user), do: p["id"]),
        room <- state.rooms,
        seat = seat_in(room, user, mine),
        seat != nil do
      Map.merge(
        %{session: session, club: club, state: state, room: room, participant_ids: mine},
        seat
      )
    end
  end

  defp seat_in(room, user, mine) do
    team =
      Enum.find(room["RoomTeams"] || [], fn room_team ->
        Enum.any?(
          room_team["RoomSpeakers"] || [],
          &(get_in(&1, ["EventParticipant", "id"]) in mine)
        )
      end)

    cond do
      room_chair?(room, user) -> %{role: :chair, room_team: nil}
      team -> %{role: :speaker, room_team: team}
      true -> nil
    end
  end

  @doc """
  The club page's "Club Spars" table: EVERY session, latest first,
  with its status from cab's records - open (registration open) |
  full (open, the limit reached) | closed | running | finished. Pure
  database, no engine call.
  """
  def club_sessions(%Club{} = club) do
    for session <- list_for_club(club) do
      %{
        session_uuid: session.uuid,
        name: session.name,
        date: session.scheduled_at || session.inserted_at,
        status:
          case stage_of(session) do
            :signup -> if full?(session), do: :full, else: :open
            :closed -> :closed
            :running -> :running
            :done -> :finished
          end,
        winner: session.winner_name
      }
    end
  end

  @doc """
  The FINISHED sessions (the standings selector), newest finish
  first, from cab's records - the winner is the engine's, copied
  verbatim at finish (rule 0).
  """
  def archive(%Club{} = club) do
    Repo.all(
      from s in Session,
        where: s.club_id == ^club.id and not is_nil(s.finished_at),
        order_by: [desc: coalesce(s.scheduled_at, s.inserted_at), desc: s.id]
    )
    |> Enum.map(fn session ->
      %{
        session_uuid: session.uuid,
        name: session.name,
        date: session.scheduled_at || session.inserted_at,
        winner: session.winner_name
      }
    end)
  end

  defp session_club(%Session{} = session) do
    case session.club do
      %Club{} = club -> club
      _not_loaded -> Repo.get!(Club, session.club_id)
    end
  end

  # an owner action runs in the engine as the person taking it; a
  # platform admin acting in someone else's club acts through that
  # club's head, since the engine knows only the club's own owners
  defp owner_actor(%User{} = user, %Club{} = club) do
    if Clubs.role_for(club, user) == :admin and Clubs.head_of(club) != nil and
         Clubs.head_of(club).id != user.id,
       do: Clubs.club_actor(club),
       else: actor_for(user)
  end

  @doc """
  Is this engine participant the user's own? A signed-in person by
  their engine account; a guest by the participant their personal
  link holds (a guest has no engine account).
  """
  def own_participant?(participant, %User{node_user_id: node_user_id} = user) do
    (is_integer(node_user_id) and participant["user_id"] == node_user_id) or
      participant["id"] in Cab.Links.participant_ids(user.id)
  end

  # a guest has no engine account: once cab has checked the seat, the
  # engine call runs as the club head; everyone else acts as themselves
  defp ballot_actor(%User{} = user, club) do
    if Cab.Links.guest?(user.id), do: Clubs.club_actor(club), else: actor_for(user)
  end

  # the motion: the room's chair, or the head; a guest chair acts as the
  # club head (the engine would only see the head)
  defp acting_for(%User{} = user, %Session{} = session, room_id) do
    club = session_club(session)
    guest? = Cab.Links.guest?(user.id)

    with {:ok, state} <- state(%{session | club: club}),
         %{} = room <- Enum.find(state.rooms, &(&1["id"] == room_id)) || {:error, :forbidden} do
      cond do
        room_chair?(room, user) and guest? ->
          Clubs.club_actor(club)

        room_chair?(room, user) ->
          actor_for(user)

        not guest? and Clubs.covers?(Clubs.role_for(club, user), :owner) ->
          owner_actor(user, club)

        true ->
          {:error, :forbidden}
      end
    end
  end

  defp actor_for(%User{} = user) do
    case Accounts.ensure_node_user(user) do
      %User{node_user_id: id} when is_integer(id) -> {:ok, id}
      _ -> {:error, dgettext("errors", "Something went wrong, try again.")}
    end
  end

  defp presence(nil), do: nil

  defp presence(string) when is_binary(string) do
    case Core.Text.trim(string) do
      "" -> nil
      trimmed -> trimmed
    end
  end
end
