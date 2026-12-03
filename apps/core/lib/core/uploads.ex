defmodule Core.Uploads do
  @moduledoc """
  Uploaded images on disk, one folder per app (its `:uploads_dir`),
  served at /uploads by the web app. Only JPEG, PNG and WebP,
  recognised by their first bytes - never by the name or type the
  browser sent; no SVG (it can carry scripts). Each file gets a random
  name and never changes. No resizing.

  An app names its folder and its size limit:

      defmodule Cab.Uploads do
        use Core.Uploads, otp_app: :cab, max_bytes: 1024 * 1024
      end

  and gets `dir/0`, `max_bytes/0`, `url/1`, `store/1` and `delete/1`.
  """

  defmacro __using__(opts) do
    otp_app = Keyword.fetch!(opts, :otp_app)
    max_bytes = Keyword.fetch!(opts, :max_bytes)

    quote do
      @doc "The folder the files live in (the app's :uploads_dir, set at boot)."
      def dir, do: Application.fetch_env!(unquote(otp_app), :uploads_dir)

      @doc "The largest file taken, in bytes."
      def max_bytes, do: unquote(max_bytes)

      @doc "Where a stored file is served."
      def url(name), do: Core.Uploads.url(name)

      @doc "Copies the file at `path` in; {:ok, name} or {:error, :type | :size}."
      def store(path), do: Core.Uploads.store(path, dir(), max_bytes())

      @doc "Deletes a stored file (nil: nothing)."
      def delete(name), do: Core.Uploads.delete(name, dir())
    end
  end

  @doc "Where a stored file is served."
  def url(name), do: "/uploads/" <> name

  @doc """
  Copies the file at `path` into `dir` under a random name, when it is
  a JPEG, PNG or WebP of at most `max_bytes`: {:ok, name} or
  {:error, :type | :size}.
  """
  def store(path, dir, max_bytes) do
    with {:ok, %{size: size}} <- File.stat(path),
         :ok <- check_size(size, max_bytes),
         {:ok, ext} <- detect(path) do
      name = Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false) <> ext
      File.mkdir_p!(dir)
      File.cp!(path, Path.join(dir, name))
      {:ok, name}
    else
      {:error, reason} when reason in [:size, :type] -> {:error, reason}
      {:error, _} -> {:error, :type}
    end
  end

  @doc "Deletes `name` from `dir` (only a bare name; nil: nothing)."
  def delete(nil, _dir), do: :ok

  def delete(name, dir) do
    _ = File.rm(Path.join(dir, Path.basename(name)))
    :ok
  end

  defp check_size(0, _max), do: {:error, :type}
  defp check_size(size, max) when size <= max, do: :ok
  defp check_size(_size, _max), do: {:error, :size}

  defp detect(path) do
    case File.open(path, [:read, :binary], &IO.binread(&1, 12)) do
      {:ok, <<0xFF, 0xD8, 0xFF, _::binary>>} -> {:ok, ".jpg"}
      {:ok, <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, _::binary>>} -> {:ok, ".png"}
      {:ok, <<"RIFF", _::binary-size(4), "WEBP">>} -> {:ok, ".webp"}
      _ -> {:error, :type}
    end
  end
end
