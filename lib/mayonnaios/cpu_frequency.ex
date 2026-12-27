defmodule MayonnaiOS.CpuFrequency do
  @moduledoc """
  Loads the CPU frequency driver, and lets the kernel pick the speed.

  Without it the cores stay for the whole session at the 1008 MHz and 0.90 V
  U-Boot left them at, which is less voltage than most speed grades of this
  chip are specified for at that frequency. The driver reads the chip's speed
  grade and then sets frequency and voltage together, from 480 MHz up.

  Nothing else loads it: `sun50i-cpufreq-nvmem` is built as a module, and it
  matches the machine rather than a device, so no uevent asks for it. See
  `MayonnaiOS.LowPower.Governor`, whose `powersave` is a module as well.
  """

  require Logger

  alias MayonnaiOS.LowPower.Governor

  @modules ["sun50i-cpufreq-nvmem", "cpufreq_powersave"]
  @governor "schedutil"

  @doc """
  Load the modules and put every policy on `schedutil`.

  Options, for tests:

    * `:modprobe` -- `fn module -> :ok | {:error, term} end`
    * `:attempts` -- how many times to look for a policy, 100 ms apart
  """
  @spec start(keyword()) :: :ok | {:error, :no_policy}
  def start(opts \\ []) do
    modprobe = Keyword.get(opts, :modprobe, &modprobe/1)

    for module <- @modules, {:error, reason} <- [modprobe.(module)] do
      Logger.warning("[cpu_frequency] could not load #{module}: #{inspect(reason)}")
    end

    case await_policies(Keyword.get(opts, :attempts, 20)) do
      [] ->
        Logger.warning("[cpu_frequency] no cpufreq policy; the CPU stays at U-Boot's speed")
        {:error, :no_policy}

      paths ->
        Enum.each(paths, &set_governor/1)
    end
  end

  defp await_policies(attempts) do
    case Governor.governor_files() do
      [] when attempts > 1 ->
        Process.sleep(100)
        await_policies(attempts - 1)

      paths ->
        paths
    end
  end

  defp set_governor(path) do
    with {:error, reason} <- File.write(path, @governor) do
      Logger.warning("[cpu_frequency] #{path} would not take #{@governor}: #{inspect(reason)}")
    end
  end

  defp modprobe(module) do
    case System.cmd("modprobe", [module], stderr_to_stdout: true) do
      {_output, 0} -> :ok
      {output, status} -> {:error, {status, String.trim(output)}}
    end
  rescue
    error in ErlangError -> {:error, error.original}
  end

  defmodule Startup do
    @moduledoc """
    Runs `MayonnaiOS.CpuFrequency.start/1` once at boot, without holding up
    the children after it.
    """

    use Task, restart: :temporary

    def start_link(_opts), do: Task.start_link(__MODULE__, :run, [])

    def run, do: MayonnaiOS.CpuFrequency.start()
  end
end
