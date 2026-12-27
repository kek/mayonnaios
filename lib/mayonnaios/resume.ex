defmodule MayonnaiOS.Resume do
  @moduledoc """
  Carries a RetroArch game across a power-off.

  `save/3` asks the running RetroArch for a save state as the device goes to
  sleep. Waking discards it. If the device is switched off instead -- by the
  timer, or by the battery -- the next boot finds it with `pending/0` and
  `claim/1` hands it to RetroArch.

  ## Why at the start of sleep

  Saving at the moment of power-off would mean waking the game, with sound,
  hours later in somebody's bag. Saving first also covers the endings nobody
  planned: a flat battery, or a suspend that never comes back.

  ## Why not RetroArch's own auto save state

  `savestate_auto_save` and `savestate_auto_load` act on every exit and every
  launch, so quitting a game from the menu would never start it afresh. This
  is used once, after a sleep that did not end in a wake.

  ## How the state gets in and out

  Out: `SAVE_STATE` on RetroArch's stdin (`stdin_cmd_enable`, written by
  `MayonnaiOS.Cores`), which the launcher points at a file. It writes `<game>.state` for whichever slot is
  selected, so the player's own states for that game are renamed out of the
  way first and put back afterwards.

  In: `-e 0`, which loads `<game>.state0.entry`. No other launch looks at it.

  ## Used at most once

  `claim/1` destroys the marker, and syncs that to the card, before RetroArch
  starts. A state that hangs the device cannot hang the next boot as well.
  Starting any game discards it too: an old state contains an old battery
  save, and must not come back after newer progress.
  """

  require Logger

  alias MayonnaiOS.Cores

  @default_dir "/root/.config/mayonnaios/resume"
  @kept ".mayonnaios-kept-"
  @timeout 3_000
  @poll_ms 50

  @type game :: %{system: String.t(), rom: String.t(), core: String.t()}

  @spec dir() :: String.t()
  def dir, do: Application.get_env(:mayonnaios, :resume_dir, @default_dir)

  @doc "Where RetroArch writes save states."
  @spec states_dir() :: String.t()
  def states_dir do
    Application.get_env(:mayonnaios, :retroarch_state_dir) ||
      Path.join(Path.dirname(Cores.retroarch_config()), "states")
  end

  @doc """
  Snapshot the running game. `send` delivers one command to it.

  Blocks until RetroArch has written the whole state, or gives up: a core
  without save states never writes one.
  """
  @spec save(game(), (String.t() -> term()), keyword()) :: :ok | {:error, term()}
  def save(game, send, opts \\ []) do
    discard()
    restore_kept()
    prefix = state_prefix(game.rom)
    kept = move_aside(prefix)

    result =
      try do
        send.("SAVE_STATE\n")
        deadline = now() + Keyword.get(opts, :timeout, @timeout)

        with {:ok, path} <- await_state(prefix, deadline), do: store(game, path, prefix)
      after
        # Whatever is there now is ours, finished or not.
        Enum.each(state_files(prefix), &File.rm/1)
        Enum.each(kept, &put_back/1)
      end

    case result do
      :ok -> Logger.info("[resume] saved #{Path.basename(game.rom)}")
      {:error, reason} -> Logger.warning("[resume] no snapshot: #{inspect(reason)}")
    end

    result
  end

  @doc "Forget the snapshot."
  @spec discard() :: :ok
  def discard do
    if File.exists?(marker()) do
      # Emptied and synced before it is removed. There is no way to sync a
      # directory from here, and an empty marker is as good as none.
      _ = write_synced(marker(), "")
      File.rm(marker())
    end

    File.rm(snapshot())
    :ok
  end

  @doc """
  The game to continue, if there is one and it can still be continued.

  A save state only means something to the core that wrote it, so an updated
  core discards it. A missing ROM does not: the card may be back next time.
  """
  @spec pending() :: {:ok, game()} | :none
  def pending do
    restore_kept()

    with {:ok, data} when data != "" <- File.read(marker()),
         {:ok, game} <- decode(data),
         true <- File.regular?(snapshot()) do
      cond do
        not File.regular?(game.rom) ->
          Logger.warning("[resume] #{game.rom} is not there")
          :none

        not File.exists?(game.core) ->
          Logger.warning("[resume] #{game.core} is not there")
          :none

        core_stamp(game.core) != game.stamp ->
          Logger.warning("[resume] #{game.core} has changed since the snapshot")
          discard()
          :none

        true ->
          {:ok, game}
      end
    else
      _ -> :none
    end
  end

  @doc "Use the snapshot up, returning the RetroArch arguments that load it."
  @spec claim(game()) :: {:ok, [String.t()]} | {:error, term()}
  def claim(game) do
    entry = Path.join(states_dir(), game.state <> "0.entry")

    with :ok <- write_synced(marker(), ""),
         _ = File.rm(marker()),
         :ok <- File.mkdir_p(Path.dirname(entry)),
         :ok <- File.rename(snapshot(), entry) do
      {:ok, ["-e", "0"]}
    end
  end

  @doc """
  Whether these bytes are a finished RetroArch save state.

  RetroArch writes the file in place over several frames, so existing is not
  enough. Both of its formats say how long they are.
  """
  @spec complete?(binary()) :: boolean()
  def complete?(<<"#RZIPv", 1, "#", chunk::little-32, total::little-64, chunks::binary>>)
      when chunk > 0 and total > 0,
      do: rzip_chunks?(chunks, div(total + chunk - 1, chunk))

  def complete?(<<"RASTATE", _version, blocks::binary>>), do: rastate_blocks?(blocks)
  def complete?(_data), do: false

  defp rzip_chunks?("", 0), do: true

  defp rzip_chunks?(<<size::little-32, _chunk::binary-size(size), rest::binary>>, left)
       when left > 0,
       do: rzip_chunks?(rest, left - 1)

  defp rzip_chunks?(_data, _left), do: false

  defp rastate_blocks?(<<"END ", _size::32, _rest::binary>>), do: true

  defp rastate_blocks?(<<_name::binary-size(4), size::little-32, rest::binary>>) do
    padded = div(size + 7, 8) * 8

    case rest do
      <<_block::binary-size(^padded), rest::binary>> -> rastate_blocks?(rest)
      _ -> false
    end
  end

  defp rastate_blocks?(_data), do: false

  defp await_state(prefix, deadline) do
    finished =
      Enum.find(state_files(prefix), fn path ->
        match?({:ok, _}, File.read(path)) and complete?(File.read!(path))
      end)

    cond do
      finished != nil ->
        {:ok, finished}

      now() >= deadline ->
        {:error, :timeout}

      true ->
        Process.sleep(@poll_ms)
        await_state(prefix, deadline)
    end
  end

  defp store(game, path, prefix) do
    state = path |> Path.dirname() |> Path.join(prefix) |> Path.relative_to(states_dir())
    marked = Map.merge(game, %{state: state, stamp: core_stamp(game.core)})

    with :ok <- File.mkdir_p(dir()),
         :ok <- File.rename(path, snapshot()),
         :ok <- sync(snapshot()),
         :ok <- write_synced(marker() <> ".tmp", :erlang.term_to_binary(marked)) do
      File.rename(marker() <> ".tmp", marker())
    end
  end

  defp decode(data) do
    case :erlang.binary_to_term(data, [:safe]) do
      %{system: _, rom: _, core: _, state: _, stamp: _} = game -> {:ok, game}
      _ -> :error
    end
  rescue
    ArgumentError -> :error
  end

  # Cores are links into versioned directories, so the target names the version.
  defp core_stamp(core) do
    target =
      case File.read_link(core) do
        {:ok, target} -> target
        {:error, _reason} -> core
      end

    case File.stat(core) do
      {:ok, %File.Stat{size: size}} -> {target, size}
      {:error, _reason} -> nil
    end
  end

  defp state_prefix(rom), do: Path.basename(rom, Path.extname(rom)) <> ".state"

  # `<game>.state` and `<game>.state<N>`. Listed rather than globbed, because
  # ROM names are full of brackets.
  defp state_files(prefix) do
    list(fn name ->
      case String.split(name, prefix, parts: 2) do
        ["", slot] -> slot =~ ~r/^\d*$/
        _ -> false
      end
    end)
  end

  defp list(match?) do
    root = states_dir()

    for dir <- [root | Enum.map(ls(root), &Path.join(root, &1))],
        name <- ls(dir),
        match?.(name),
        path = Path.join(dir, name),
        File.regular?(path),
        do: path
  end

  defp ls(dir) do
    case File.ls(dir) do
      {:ok, names} -> names
      {:error, _reason} -> []
    end
  end

  defp move_aside(prefix) do
    for path <- state_files(prefix) do
      kept = Path.join(Path.dirname(path), @kept <> Path.basename(path))
      :ok = File.rename(path, kept)
      kept
    end
  end

  # After a crash between moving them aside and putting them back.
  defp restore_kept, do: Enum.each(list(&String.starts_with?(&1, @kept)), &put_back/1)

  defp put_back(kept) do
    name = String.replace_prefix(Path.basename(kept), @kept, "")
    File.rename(kept, Path.join(Path.dirname(kept), name))
  end

  defp write_synced(path, data) do
    with :ok <- File.write(path, data), do: sync(path)
  end

  defp sync(path) do
    with {:ok, handle} <- File.open(path, [:read, :binary, :raw]) do
      result = :file.sync(handle)
      File.close(handle)
      result
    end
  end

  defp marker, do: Path.join(dir(), "game")
  defp snapshot, do: Path.join(dir(), "state")
  defp now, do: System.monotonic_time(:millisecond)
end
