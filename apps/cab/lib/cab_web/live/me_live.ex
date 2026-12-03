defmodule CabWeb.MeLive do
  @moduledoc """
  `/me` - a person's own record: the engine's figures per format (rule
  0, verbatim), their history, the feedback on their adjudication and
  their clubs (with their saved answers). What they must do lives on
  the home page (`CabWeb.HomeLive`); account settings are /account.
  """
  use CabWeb, :live_view

  alias Cab.{Accounts, Clubs, EngineApi, Events}

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user
    memberships = Clubs.list_user_memberships(user)
    clubs = for membership <- memberships, membership.status == "approved", do: membership.club

    {:ok,
     assign(socket,
       by_format: stats_by_format(user),
       memberships: memberships,
       tonight: Events.next_by_club(clubs),
       history: Events.user_history(user),
       feedback_on_me: Cab.Feedback.on_me_recent(user),
       page_title: gettext("My page")
     )}
  end

  # ?format=bp|aus: the figures of that format
  @impl true
  def handle_params(params, _uri, socket) do
    by_format = socket.assigns.by_format
    {format, stats} = chosen_stats(by_format, params["format"])

    {:noreply,
     assign(socket,
       stats: stats,
       stats_format: format,
       stats_formats: Enum.map(by_format, &elem(&1, 0))
     )}
  end

  @impl true
  def render(assigns), do: CabWeb.MeHTML.show(assigns)

  # the engine's figures per format the user has debated (Cab.Format
  # order): BP places and Australs wins never in one figure
  defp stats_by_format(user) do
    case Accounts.ensure_node_user(user) do
      %{node_user_id: id} when is_integer(id) ->
        for format <- Cab.Format.all(),
            {:ok, %{} = stats} <- [EngineApi.user_stats(id, id, format.code)],
            (get_in(stats, ["overview", "total_debates_ranked"]) || 0) > 0,
            do: {format, stats}

      _ ->
        []
    end
  end

  # the format asked for, else the one debated most
  defp chosen_stats([], _asked), do: {nil, nil}

  defp chosen_stats(by_format, asked) do
    Enum.find(by_format, fn {format, _stats} -> format.key == asked end) ||
      Enum.max_by(by_format, fn {_format, stats} -> stats["overview"]["total_debates_ranked"] end)
  end
end
