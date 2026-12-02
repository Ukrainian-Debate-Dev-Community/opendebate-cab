defmodule Cab.Standings do
  @moduledoc """
  RULE 0 - ENGINE STATISTICS ONLY. Standings are shown PER EVENT,
  verbatim as the engine returns them:

    * teams    - GET /events/:id/standings/calculated/teams
    * speakers - GET /events/:id/standings/calculated/speakers
    * adjudicators - GET /events/:id/stats/adjudicators
    * clubs    - plain counts from cab's records (members, events,
                 rooms)

  Which event is shown comes from cab's records (finished_at) - one
  engine call per tab, the standings themselves. No cab-side math.
  """

  import Ecto.Query

  alias Cab.Clubs
  alias Cab.Clubs.Club
  alias Cab.{EngineApi, Repo, Events}
  alias Cab.Events.Event

  @tabs ~w(teams speakers adjudicators clubs)

  def tabs, do: @tabs

  @doc """
  The latest finished event, platform-wide (archived and private
  clubs excluded) or scoped to one club - straight from cab's records.
  Returns `%{event, club, actor}` or `nil` (none finished).
  """
  def latest_finished do
    Repo.one(
      from s in Event,
        join: c in assoc(s, :club),
        where: not is_nil(s.finished_at) and is_nil(c.archived_at) and not c.is_private,
        order_by: [desc: s.finished_at],
        limit: 1,
        preload: [club: c]
    )
    |> scope()
  end

  def latest_finished(%Club{} = club) do
    Repo.one(
      from s in Event,
        where: s.club_id == ^club.id and not is_nil(s.finished_at),
        order_by: [desc: s.finished_at],
        limit: 1
    )
    |> then(&(&1 && %{&1 | club: club}))
    |> scope()
  end

  @doc """
  The scope for ONE chosen event (the club standings selector) -
  same shape as `latest_finished/1`, nil unless that event finished.
  """
  def finished(%Event{} = event), do: scope(event)

  defp scope(%Event{finished_at: %DateTime{}} = event) do
    case Clubs.club_actor(event.club) do
      {:ok, actor} -> %{event: event, club: event.club, actor: actor}
      _ -> nil
    end
  end

  defp scope(_session), do: nil

  @doc """
  Engine calculated team standings for the scope's event, verbatim
  (`[%{"name" => _, "total_points" => _}, ...]` as returned).
  """
  def teams(%{actor: actor, event: event}) do
    case EngineApi.team_standings(actor, event.engine_event_id) do
      {:ok, rows} -> rows
      {:error, _message} -> []
    end
  end

  @doc """
  Engine calculated speaker standings for the scope's event, verbatim
  (`[%{"name" => _, "total_points" => _, "average_score" => _,
  "speeches" => _}, ...]`: the raw sum of speech scores, their average
  and count).
  """
  def speakers(%{actor: actor, event: event}) do
    case EngineApi.speaker_standings(actor, event.engine_event_id) do
      {:ok, rows} -> rows
      {:error, _message} -> []
    end
  end

  @doc """
  Adjudicators of the scope's event - the ENGINE's adjudicator stats
  verbatim (`GET /events/:id/stats/adjudicators`): `[{id, name,
  rooms_adjudicated, avg_feedback}]`, rule 0.
  """
  def adjudicators(%{actor: actor, event: event}) do
    case EngineApi.adjudicator_stats(actor, event.engine_event_id, Cab.Feedback.base()) do
      {:ok, rows} -> rows
      {:error, _message} -> []
    end
  end

  @doc """
  The formats a club has finished events in (Cab.Format order), from
  cab's records: the club standings offer one table per format.
  """
  def club_formats(%Club{} = club) do
    played =
      Repo.all(
        from s in Event,
          where: s.club_id == ^club.id and not is_nil(s.finished_at),
          distinct: true,
          select: s.format
      )

    Enum.filter(Cab.Format.all(), &(&1.key in played))
  end

  @doc """
  A club's speakers over ALL its finished events of one format (nil:
  every format) - the engine's organisation standings verbatim (rule
  0): total points, average, speeches per person.
  """
  def club_speakers(%Club{} = club, format \\ nil) do
    with {:ok, actor} <- Clubs.club_actor(club),
         {:ok, rows} <-
           EngineApi.organisation_speaker_standings(
             actor,
             club.engine_organisation_id,
             format && format.code
           ) do
      rows
    else
      _ -> []
    end
  end

  @doc """
  A club's adjudicators over ALL its finished events - the engine's
  organisation stats verbatim: rooms adjudicated, feedback count and
  the average feedback with the base vote.
  """
  def club_adjudicators(%Club{} = club) do
    with {:ok, actor} <- Clubs.club_actor(club),
         {:ok, rows} <-
           EngineApi.organisation_adjudicator_stats(
             actor,
             club.engine_organisation_id,
             Cab.Feedback.base()
           ) do
      rows
    else
      _ -> []
    end
  end

  @doc """
  The clubs tab: plain counts per public club from cab's records -
  members, events and rooms made. Most members first.
  """
  def clubs do
    clubs = Enum.reject(Clubs.list_clubs(), & &1.is_private)
    ids = Enum.map(clubs, & &1.id)
    members = Clubs.member_counts(ids)
    events = Events.event_counts(ids)
    rooms = Events.room_counts(ids)

    clubs
    |> Enum.map(fn club ->
      %{
        club: club,
        members: members[club.id] || 0,
        events: events[club.id] || 0,
        rooms: rooms[club.id] || 0
      }
    end)
    |> Enum.sort_by(&{-&1.members, &1.club.name})
  end
end
