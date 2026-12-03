defmodule PublicWeb.Clubs do
  @moduledoc """
  Clubs as cab keeps them, read downward: every club that is not
  archived, with its public profile (name, city, meeting time, contacts,
  format, language, audience and logo). the site stores nothing
  about a club.
  """

  def list, do: Cab.Clubs.list_clubs()

  def get(uuid) do
    case Ecto.UUID.cast(uuid) do
      {:ok, uuid} ->
        case Cab.Clubs.get_by_uuid(uuid) do
          %{archived_at: nil} = club -> club
          _ -> nil
        end

      :error ->
        nil
    end
  end

  @doc "The club's logo as cab serves it (its API's logo_url), nil without one."
  def logo_url(club), do: CabWeb.ClubProfile.logo_url(club)

  defdelegate city_counts(clubs), to: Cab.Clubs

  def member_count(club), do: Map.get(Cab.Clubs.member_counts([club.id]), club.id, 0)

  def head_name(club) do
    case Enum.find(Cab.Clubs.list_members(club), &(&1.role == "head")) do
      nil -> nil
      m -> PublicWeb.Site.display_name(m.user)
    end
  end

  defdelegate formats(clubs), to: Cab.Clubs, as: :formats_named
  defdelegate filter(clubs, params), to: Cab.Clubs
end
