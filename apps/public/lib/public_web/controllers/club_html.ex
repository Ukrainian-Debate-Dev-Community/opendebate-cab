defmodule PublicWeb.ClubHTML do
  use PublicWeb, :html

  alias PublicWeb.Clubs

  embed_templates "club_html/*"

  def labels(values, labeler), do: Enum.map_join(values || [], ", ", labeler)

  # a filter's {value, label} pairs
  defp choices(values, labeler), do: for(v <- values, do: {v, labeler.(v)})
end
