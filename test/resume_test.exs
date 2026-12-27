defmodule MayonnaiOS.ResumeTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias MayonnaiOS.Resume

  @raw "RASTATE" <>
         <<1>> <> "MEM " <> <<3::little-32>> <> "abc" <> <<0::40>> <> "END " <> <<0::32>>
  @rzip "#RZIPv" <>
          <<1>> <>
          "#" <>
          <<4::little-32, 6::little-64>> <>
          <<2::little-32, "xx", 1::little-32, "y">>

  setup do
    root = Path.join(System.tmp_dir!(), "resume-#{System.unique_integer([:positive])}")
    states = Path.join(root, "states")
    File.mkdir_p!(Path.join(states, "Snes9x"))
    Application.put_env(:mayonnaios, :resume_dir, Path.join(root, "resume"))
    Application.put_env(:mayonnaios, :retroarch_state_dir, states)

    on_exit(fn ->
      Application.delete_env(:mayonnaios, :resume_dir)
      Application.delete_env(:mayonnaios, :retroarch_state_dir)
      File.rm_rf!(root)
    end)

    # Brackets, because ROM names have them and they are glob characters.
    rom = Path.join(root, "Chrono [T] (USA).sfc")
    core = Path.join(root, "snes9x_libretro.so")
    File.write!(rom, "rom")
    File.write!(core, "core")

    state = Path.join(states, "Snes9x/Chrono [T] (USA).state")
    {:ok, game: %{system: "snes", rom: rom, core: core}, state: state}
  end

  defp retroarch(path, data \\ @raw) do
    fn "SAVE_STATE\n" -> File.write!(path, data) end
  end

  test "knows a finished state from an unfinished one" do
    for state <- [@raw, @rzip] do
      assert Resume.complete?(state)

      for size <- 0..(byte_size(state) - 5),
          do: refute(Resume.complete?(binary_part(state, 0, size)))
    end

    # The size in an RZIP header is written last.
    refute Resume.complete?("#RZIPv" <> <<1>> <> "#" <> <<4::little-32, 0::64>>)
  end

  test "a saved game is pending, and is claimed exactly once", %{game: game, state: state} do
    assert Resume.pending() == :none
    assert Resume.save(game, retroarch(state)) == :ok
    refute File.exists?(state)

    assert {:ok, pending} = Resume.pending()
    assert Map.take(pending, [:system, :rom, :core]) == game

    assert Resume.claim(pending) == {:ok, ["-e", "0"]}
    assert File.read!(state <> "0.entry") == @raw
    assert Resume.pending() == :none
  end

  test "the player's own states are untouched", %{game: game, state: state} do
    File.write!(state, "mine")
    File.write!(state <> "3", "mine too")

    assert Resume.save(game, retroarch(state <> "3")) == :ok
    assert File.read!(state) == "mine"
    assert File.read!(state <> "3") == "mine too"

    {:ok, pending} = Resume.pending()
    {:ok, _args} = Resume.claim(pending)
    assert File.read!(state <> "0.entry") == @raw
  end

  test "states set aside by an interrupted save come back", %{state: state} do
    kept = Path.join(Path.dirname(state), ".mayonnaios-kept-" <> Path.basename(state))
    File.write!(kept, "mine")
    Resume.pending()
    assert File.read!(state) == "mine"
  end

  test "an unfinished state is no snapshot", %{game: game, state: state} do
    File.write!(state, "mine")
    partial = binary_part(@raw, 0, 12)

    capture_log(fn ->
      assert Resume.save(game, retroarch(state, partial), timeout: 60) == {:error, :timeout}
    end)

    assert Resume.pending() == :none
    assert File.read!(state) == "mine"
  end

  test "waking discards it", %{game: game, state: state} do
    :ok = Resume.save(game, retroarch(state))
    assert Resume.discard() == :ok
    assert Resume.pending() == :none
  end

  test "a changed core discards it, a missing ROM only waits", %{game: game, state: state} do
    :ok = Resume.save(game, retroarch(state))

    capture_log(fn ->
      File.rename!(game.rom, game.rom <> ".away")
      assert Resume.pending() == :none
      File.rename!(game.rom <> ".away", game.rom)
      assert {:ok, _} = Resume.pending()

      File.write!(game.core, "a newer core")
      assert Resume.pending() == :none
      File.write!(game.core, "core")
      assert Resume.pending() == :none
    end)
  end
end
