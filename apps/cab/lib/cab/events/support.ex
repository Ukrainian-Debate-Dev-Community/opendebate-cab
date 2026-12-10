defmodule Cab.Events.Support do
  @moduledoc false

  import Ecto.Query

  use Gettext, backend: CabWeb.Gettext

  alias Cab.Accounts
  alias Cab.Accounts.User
  alias Cab.Clubs
  alias Cab.Clubs.Club
  alias Cab.Repo
  alias Cab.Events.{Event, Live}

  def topic(uuid), do: "event:" <> uuid

  def notify(result, event) do
    if result == :ok or match?({:ok, _}, result), do: Live.broadcast(event)
    result
  end

  def find_participant(participants, participant_id) do
    case Enum.find(participants, &(&1["id"] == participant_id)) do
      nil -> {:error, dgettext("errors", "That person isn't in this event.")}
      participant -> {:ok, participant}
    end
  end

  # most flows only need the round's id - the stamp answers without
  # an engine call; legacy rows fall back to the lookup
  def event_round_id(_actor, %Event{engine_round_id: id}) when is_integer(id), do: {:ok, id}

  def event_round_id(actor, %Event{} = event) do
    with {:ok, round} <- Live.round_by_sequence(actor, event.engine_event_id, 1),
         do: {:ok, round["id"]}
  end

  # the lifecycle gates: sign-ups while :signup, composition while
  # :closed - anything else is a 409 for the API, a flash for HTML
  def require_stage(%{stage: stage}, stage), do: :ok

  def require_stage(_session, :signup),
    do: {:error, :conflict, dgettext("errors", "Registration is not open.")}

  def require_stage(_session, :closed),
    do: {:error, :conflict, dgettext("errors", "Rooms are made after registration closes.")}

  # writes a lifecycle fact onto the event row - unconditionally: the
  # struct in hand may be stale, so a changeset diff could skip it
  def record(%Event{id: id}, changes) do
    from(s in Event, where: s.id == ^id)
    |> Repo.update_all(set: Keyword.put(changes, :updated_at, DateTime.utc_now(:second)))
  end

  def event_club(%Event{} = event) do
    case event.club do
      %Club{} = club -> club
      _not_loaded -> Repo.get!(Club, event.club_id)
    end
  end

  # an owner action runs in the engine as the person taking it; a
  # platform admin acting in someone else's club acts through that
  # club's head, since the engine knows only the club's own owners
  def owner_actor(%User{} = user, %Club{} = club) do
    if Clubs.role_for(club, user) == :admin and Clubs.head_of(club) != nil and
         Clubs.head_of(club).id != user.id,
       do: Clubs.club_actor(club),
       else: actor_for(user)
  end

  def actor_for(%User{} = user) do
    case Accounts.ensure_node_user(user) do
      %User{node_user_id: id} when is_integer(id) -> {:ok, id}
      _ -> {:error, dgettext("errors", "Something went wrong, try again.")}
    end
  end

  def presence(nil), do: nil

  def presence(string) when is_binary(string) do
    case Core.Text.trim(string) do
      "" -> nil
      trimmed -> trimmed
    end
  end
end
