defmodule CabWeb.ClubProfile do
  @moduledoc """
  Labels for the club profile facts (format, language, audience), the
  address of the club's logo and a refused save's message.
  """
  use Gettext, backend: CabWeb.Gettext

  alias Cab.Clubs.Club

  @doc """
  The formats the profile offers: those a head can choose now
  (Cab.Format.available/1), any the club already names, then other.
  """
  def format_options(available, chosen \\ []) do
    keys = Enum.map(available, & &1.key)
    kept = Enum.filter(chosen || [], &(&1 in Cab.Format.keys() and &1 not in keys))
    Enum.map(keys ++ kept ++ ["other"], &{format(&1), &1})
  end

  @doc """
  The directory's filters as `{value, label}` pairs, as the public site
  offers them: only what some of `clubs` name - their formats (in cab's
  order), languages and audiences.
  """
  def filter_choices(:format, clubs),
    do: for(key <- Cab.Clubs.formats_named(clubs), do: {key, capital(format(key))})

  def filter_choices(:language, clubs),
    do: for(key <- named(clubs, :languages, ~w(uk en)), do: {key, capital(language(key))})

  def filter_choices(:audience, clubs),
    do:
      for(
        key <- named(clubs, :audiences, ~w(school university open)),
        do: {key, capital(audience(key))}
      )

  defp named(clubs, field, keys) do
    named = MapSet.new(Enum.flat_map(clubs, &(Map.get(&1, field) || [])))
    Enum.filter(keys, &MapSet.member?(named, &1))
  end

  defp capital(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest

  def language_options, do: Enum.map(Club.languages(), &{language(&1), &1})
  def audience_options, do: Enum.map(Club.audiences(), &{audience(&1), &1})

  @doc "The logo's path on cab, nil without one."
  def logo_path(%{logo: logo}) when is_binary(logo), do: Cab.Uploads.path(logo)
  def logo_path(_club), do: nil

  @doc "The logo's absolute address on cab (the API's logo_url), nil without one."
  def logo_url(club) do
    if path = logo_path(club), do: CabWeb.Endpoint.url() <> path
  end

  @doc "A club's formats in words; `other` is the club's own text when it typed one."
  def formats(values, other \\ nil), do: words(values, &format/1, other)
  def languages(values, other \\ nil), do: words(values, &language/1, other)
  def audiences(values), do: words(values, &audience/1, nil)

  defp words([], _label, _other), do: nil

  defp words(values, label, other) do
    values
    |> Enum.map(fn
      "other" when is_binary(other) and other != "" -> other
      value -> label.(value)
    end)
    |> Enum.join(", ")
  end

  @text_fields ~w(name city meeting_info description contacts format_other language_other)a

  @doc "A refused profile save in one line: the first field that is wrong, and why."
  def save_error(%Ecto.Changeset{} = changeset) do
    case Cab.Text.first_error(changeset, @text_fields) do
      {field, message} -> gettext("%{field}: %{error}", field: field_label(field), error: message)
      nil -> gettext("Something went wrong, try again.")
    end
  end

  @doc """
  A refused profile save's errors by the form's block names, for
  `form_for`: an "other" text's error sits on its choice's block.
  """
  def field_errors(%Ecto.Changeset{} = changeset) do
    for field <- @text_fields,
        {^field, message} <- [Cab.Text.first_error(changeset, [field])],
        into: %{},
        do: {block(field), message}
  end

  defp block(:format_other), do: :formats
  defp block(:language_other), do: :languages
  defp block(field), do: field

  defp field_label(:name), do: gettext("Club name")
  defp field_label(:city), do: gettext("City")
  defp field_label(:meeting_info), do: gettext("Meetings")
  defp field_label(:description), do: gettext("About the club")
  defp field_label(:contacts), do: gettext("Contacts")
  defp field_label(:format_other), do: gettext("Format")
  defp field_label(:language_other), do: gettext("Language")

  defp format("other"), do: gettext("other format")
  defp format(key), do: CabWeb.EventFormat.format_name(key)

  defp language("uk"), do: gettext("Ukrainian")
  defp language("en"), do: gettext("English")
  defp language(_), do: gettext("other language")

  defp audience("school"), do: gettext("school students")
  defp audience("university"), do: gettext("university students")
  defp audience(_), do: gettext("open to all")
end
