defmodule MayonnaiOS.DeepSleep do
  @moduledoc """
  Suspend-to-RAM: memory in self-refresh and everything else stopped.

  Only where the kernel offers `deep` in `/sys/power/mem_sleep`, which on the
  H700 takes boot firmware with a SYSTEM_SUSPEND implementation. That part
  lives in the bootloader, and a firmware upgrade does not replace the
  bootloader, so upgraded software can well run on a device without it. The
  setting is hidden there and `enabled?/0` is false whatever was stored.

  Off by default until it has been proven on the hardware.
  """

  require Logger

  alias MayonnaiOS.Setting

  @default_path "/root/.config/mayonnaios/deep_sleep"

  # Reading wakeup_count blocks while a wakeup is being handled. The launcher
  # calls this, and a launcher that is blocked has no buttons.
  @wakeup_timeout 1_000

  @type result :: %{woke: :alarm | :other, seconds: non_neg_integer()}

  @spec path() :: String.t()
  def path, do: Application.get_env(:mayonnaios, :deep_sleep_path, @default_path)

  @doc "Whether this device can suspend to RAM at all."
  @spec available?() :: boolean()
  def available? do
    case File.read(sys("power/mem_sleep")) do
      {:ok, modes} -> modes |> String.split(~r/[\s\[\]]+/, trim: true) |> Enum.member?("deep")
      {:error, _reason} -> false
    end
  end

  @spec enabled?() :: boolean()
  def enabled?, do: Setting.read(path()) == "enabled" and available?()

  @spec toggle() :: {:ok, boolean()} | {:error, File.posix()}
  def toggle do
    enabled = not enabled?()

    with :ok <- Setting.write(path(), if(enabled, do: "enabled", else: "disabled")),
         do: {:ok, enabled}
  end

  @doc """
  Seconds on a clock that keeps counting through suspend.

  Erlang's monotonic time stops while suspended. The RTC does not.
  """
  @spec clock() :: integer()
  def clock do
    with {:ok, text} <- File.read(sys("class/rtc/rtc0/since_epoch")),
         {seconds, _rest} <- Integer.parse(text) do
      seconds
    else
      _ -> System.os_time(:second)
    end
  end

  @doc """
  Note the wakeups so far, for `suspend/2` to compare against.

  Called a moment before `suspend/2`, so that a lid opened in between stops
  the suspend instead of being slept through.
  """
  @spec prepare() :: String.t() | nil
  def prepare do
    task = Task.async(fn -> File.read(sys("power/wakeup_count")) end)

    case Task.yield(task, @wakeup_timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:ok, count}} -> String.trim(count)
      _ -> nil
    end
  end

  @doc """
  Suspend, and return when something wakes the device.

  With `seconds`, the RTC wakes it after that long and the result says
  `:alarm`. A suspend that did not happen returns at once with a `seconds` of
  zero; the caller counts those and gives up.
  """
  @spec suspend(String.t() | nil, pos_integer() | nil) :: result()
  def suspend(count, seconds) do
    started = clock()

    result =
      with :ok <- set_alarm(seconds),
           :ok <- check_wakeups(count),
           :ok <- File.write(sys("power/mem_sleep"), "deep") do
        File.write(sys("power/state"), "mem")
      end

    slept = max(clock() - started, 0)
    clear_alarm()

    case result do
      :ok ->
        Logger.info("[deep_sleep] slept #{slept} s")
        %{woke: if(seconds != nil and slept >= seconds, do: :alarm, else: :other), seconds: slept}

      {:error, reason} ->
        Logger.warning("[deep_sleep] did not suspend: #{inspect(reason)}")
        %{woke: :other, seconds: 0}
    end
  end

  defp check_wakeups(nil), do: {:error, :wakeup_in_progress}
  defp check_wakeups(count), do: File.write(sys("power/wakeup_count"), count)

  defp set_alarm(nil), do: clear_alarm()

  # Cleared first: the kernel refuses a new alarm while one is pending.
  defp set_alarm(seconds) do
    clear_alarm()
    File.write(alarm(), "+#{seconds}")
  end

  defp clear_alarm do
    _ = File.write(alarm(), "0")
    :ok
  end

  defp alarm, do: sys("class/rtc/rtc0/wakealarm")

  defp sys(path), do: Path.join(Application.get_env(:mayonnaios, :sysfs_root, "/sys"), path)
end
