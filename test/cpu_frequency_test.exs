defmodule MayonnaiOS.CpuFrequencyTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias MayonnaiOS.CpuFrequency

  setup do
    dir = Path.join(System.tmp_dir!(), "cpufreq-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    before = Application.fetch_env(:mayonnaios, :cpufreq_dir)
    Application.put_env(:mayonnaios, :cpufreq_dir, dir)

    on_exit(fn ->
      case before do
        {:ok, value} -> Application.put_env(:mayonnaios, :cpufreq_dir, value)
        :error -> Application.delete_env(:mayonnaios, :cpufreq_dir)
      end

      File.rm_rf!(dir)
    end)

    {:ok, governor: Path.join([dir, "policy0", "scaling_governor"])}
  end

  test "loads the driver, then sets the governor of the policy it brings", %{governor: governor} do
    test = self()

    modprobe = fn module ->
      send(test, {:modprobe, module})
      File.mkdir_p!(Path.dirname(governor))
      File.write!(governor, "performance\n")
      :ok
    end

    assert :ok = CpuFrequency.start(modprobe: modprobe)
    assert_received {:modprobe, "sun50i-cpufreq-nvmem"}
    assert_received {:modprobe, "cpufreq_powersave"}
    assert File.read!(governor) == "schedutil"
  end

  test "a driver that will not load is logged, not a crash" do
    log =
      capture_log(fn ->
        assert {:error, :no_policy} =
                 CpuFrequency.start(modprobe: fn _ -> {:error, :enoent} end, attempts: 1)
      end)

    assert log =~ "sun50i-cpufreq-nvmem"
    assert log =~ "no cpufreq policy"
  end
end
