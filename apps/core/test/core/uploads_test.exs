defmodule Core.UploadsTest do
  use ExUnit.Case, async: true

  alias Core.Uploads

  @png <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13>>

  setup do
    dir = Path.join(System.tmp_dir!(), "core-uploads-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  defp file(dir, name, bytes) do
    File.mkdir_p!(dir)
    path = Path.join(dir, name)
    File.write!(path, bytes)
    path
  end

  test "an image is known by its first bytes, kept under a random name", %{dir: dir} do
    src = file(dir <> "-in", "logo.txt", @png)
    on_exit(fn -> File.rm_rf!(dir <> "-in") end)

    assert {:ok, name} = Uploads.store(src, dir, 1024)
    assert name =~ ~r/^[A-Za-z0-9_-]{24}\.png$/
    assert File.read!(Path.join(dir, name)) == @png
    assert Uploads.url(name) == "/uploads/" <> name

    assert :ok = Uploads.delete(name, dir)
    refute File.exists?(Path.join(dir, name))
    assert :ok = Uploads.delete(nil, dir)
  end

  test "anything else, an empty file or one too big is refused", %{dir: dir} do
    src = dir <> "-in"
    on_exit(fn -> File.rm_rf!(src) end)

    assert {:error, :type} = Uploads.store(file(src, "a.svg", "<svg onload=x>"), dir, 1024)
    assert {:error, :type} = Uploads.store(file(src, "b.png", ""), dir, 1024)
    assert {:error, :size} = Uploads.store(file(src, "c.png", @png <> :binary.copy("x", 64)), dir, 16)
    assert {:error, :type} = Uploads.store(Path.join(src, "missing.png"), dir, 1024)
  end

  test "delete takes a bare name only", %{dir: dir} do
    outside = file(dir <> "-other", "keep.png", @png)
    on_exit(fn -> File.rm_rf!(dir <> "-other") end)

    assert :ok = Uploads.delete("../" <> Path.basename(dir <> "-other") <> "/keep.png", dir)
    assert File.exists?(outside)
  end
end
