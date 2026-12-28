defmodule MayonnaiOS.SleepLog do
  @moduledoc """
  What each sleep cost, on the writable partition.

  The ordinary log is in memory, so a device that powers off asleep takes the
  explanation with it. This keeps one line per event -- going to sleep, every
  suspend and resume, giving up on deep sleep, waking, powering off -- with
  the battery at that moment and the kernel's own suspend counters.

  Written through to the card, because the next thing to happen may be a
  reset. Never fails: a sleep must not depend on its own bookkeeping.
  """

  alias MayonnaiOS.Power

  @default_path "/root/.config/mayonnaios/sleep.log"
  @max_bytes 128 * 1024

  @spec path() :: String.t()
  def path, do: Application.get_env(:mayonnaios, :sleep_log_path, @default_path)

  @spec note(atom(), keyword()) :: :ok
  def note(event, fields \\ []) do
    line = line(event, fields ++ battery() ++ kernel())
    rotate()

    with {:ok, file} <- :file.open(path(), [:append, :raw, :binary]) do
      _ = :file.write(file, line)
      _ = :file.sync(file)
      _ = :file.close(file)
    end

    :ok
  end

  defp line(event, fields) do
    now = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
    values = for {key, value} <- fields, value not in [nil, ""], do: " #{key}=#{value}"
    [now, " ", Atom.to_string(event), values, "\n"]
  end

  defp battery do
    values = Power.values()

    [
      battery: values.capacity,
      uv: values.voltage_uv,
      ua: values.current_ua,
      supply: Power.state(values)
    ]
  end

  defp kernel do
    [
      suspends: stat("success"),
      failed: stat("fail"),
      failed_dev: stat("last_failed_dev")
    ]
  end

  defp stat(name) do
    root = Application.get_env(:mayonnaios, :sysfs_root, "/sys")

    case File.read(Path.join([root, "power/suspend_stats", name])) do
      {:ok, value} -> String.trim(value)
      {:error, _reason} -> nil
    end
  end

  # One old file is kept, so the log is bounded and a night is never cut short
  # by the size limit falling in the middle of it.
  defp rotate do
    case File.stat(path()) do
      {:ok, %{size: size}} when size > @max_bytes -> File.rename(path(), path() <> ".1")
      _ -> :ok
    end
  end
end
