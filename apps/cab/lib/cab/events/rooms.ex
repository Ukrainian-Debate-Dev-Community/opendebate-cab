defmodule Cab.Events.Rooms do
  @moduledoc """
  Inside a room: the chair's motion and prep, the ballot, who chairs,
  the winners.
  """

  use Gettext, backend: CabWeb.Gettext

  alias Cab.Accounts.User
  alias Cab.Clubs
  alias Cab.EngineApi
  alias Cab.Format
  alias Cab.Events.{Event, Live, People, Support}

  # the most characters an event name and a motion's parts have (the
  # engine caps the keyword at 32 itself)
  @name_max 120
  @motion_max 1000
  @infoslide_max 5000
  @keyword_max 32

  @doc """
  The engine id of room number `no` (rooms are numbered by creation
  order): one rooms read when the round is known, else the full state.
  """
  def room_id_by_number(%Event{room_ids: [_ | _] = ids}, no), do: Enum.at(ids, no - 1)

  def room_id_by_number(%Event{engine_round_id: round_id} = event, no)
      when is_integer(round_id) do
    with {:ok, actor} <- Clubs.club_actor(Support.event_club(event)),
         {:ok, rooms} <- EngineApi.list_rooms(actor, round_id) do
      rooms |> Enum.map(& &1["id"]) |> Enum.sort() |> Enum.at(no - 1)
    else
      _ -> nil
    end
  end

  def room_id_by_number(%Event{} = event, no) do
    with {:ok, state} <- Live.state(event),
         %{"id" => id} <- Enum.find(state.rooms, &(&1["no"] == no)),
         do: id,
         else: (_ -> nil)
  end

  @doc "The most characters of an event name and a motion's parts, for the forms."
  def max_lengths,
    do: %{
      name: @name_max,
      motion_text: @motion_max,
      infoslide: @infoslide_max,
      keyword: @keyword_max
    }

  @doc "Sets when the room's prep ends in the engine; `nil` removes the timer."
  def set_prep_until(%Event{} = event, room_id, ends_at) do
    club = Support.event_club(event)
    value = ends_at && ends_at |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    result =
      with {:ok, actor} <- Clubs.club_actor(club) do
        EngineApi.set_room_prep(actor, room_id, value)
      end

    Support.notify(result, event)
  end

  @doc """
  The room's judge sets that room's motion (per-room motions - rooms
  of one event may debate different ones). Chair-guarded by the
  engine, with owner/organiser fall-through for the head.
  """
  def set_room_motion(%User{} = user, %Event{} = event, room_id, motion_text, attrs \\ %{}) do
    result =
      with {:ok, motion_text, attrs} <- clean_motion(motion_text, attrs),
           {:ok, actor} <- acting_for(user, event, room_id) do
        EngineApi.set_room_motion(actor, room_id, motion_text, attrs)
      end

    Support.notify(result, event)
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
  Submits a room's scored ballot in the event's format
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
  def submit_ballot(%User{} = user, %Event{} = event, room_id, scores) do
    club = Support.event_club(event)
    format = Format.of(event)

    result =
      with {:ok, entries} <- parse_ballot_entries(scores, format),
           {:ok, actor} <- ballot_actor(user, club),
           {:ok, head_actor} <- Clubs.club_actor(club),
           {:ok, round_id} <- Support.event_round_id(actor, event),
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

    Support.notify(result, event)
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
      adj["role"] == "chair" and People.own_participant?(adj["EventParticipant"] || %{}, user)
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
      nil -> {:error, dgettext("errors", "That room is not part of this event.")}
      room -> {:ok, room}
    end
  end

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
  The event's winners in one line: the people for one room,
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

  # a guest has no engine account: once cab has checked the seat, the
  # engine call runs as the club head; everyone else acts as themselves
  defp ballot_actor(%User{} = user, club) do
    if Cab.Links.guest?(user.id), do: Clubs.club_actor(club), else: Support.actor_for(user)
  end

  # the motion: the room's chair, or the head; a guest chair acts as the
  # club head (the engine would only see the head)
  defp acting_for(%User{} = user, %Event{} = event, room_id) do
    club = Support.event_club(event)
    guest? = Cab.Links.guest?(user.id)

    with {:ok, state} <- Live.state(%{event | club: club}),
         %{} = room <- Enum.find(state.rooms, &(&1["id"] == room_id)) || {:error, :forbidden} do
      cond do
        room_chair?(room, user) and guest? ->
          Clubs.club_actor(club)

        room_chair?(room, user) ->
          Support.actor_for(user)

        not guest? and Clubs.covers?(Clubs.role_for(club, user), :owner) ->
          Support.owner_actor(user, club)

        true ->
          {:error, :forbidden}
      end
    end
  end
end
