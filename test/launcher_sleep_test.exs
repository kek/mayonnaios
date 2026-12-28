defmodule MayonnaiOS.LauncherSleepTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias MayonnaiOS.Launcher

  # Both stand-ins report to the test and answer from an Agent it controls.
  defmodule Stub do
    def start(test) do
      Agent.start_link(
        fn -> %{test: test, deep: false, clock: 0, suspends: [], save: :ok, pending: :none} end,
        name: __MODULE__
      )
    end

    def set(values), do: Agent.update(__MODULE__, &Map.merge(&1, Map.new(values)))
    def get(key), do: Agent.get(__MODULE__, &Map.fetch!(&1, key))
    def tell(message), do: send(get(:test), message)

    def next_suspend do
      Agent.get_and_update(__MODULE__, fn
        %{suspends: [next | rest]} = state -> {next, %{state | suspends: rest}}
        state -> {%{woke: :other, seconds: 100}, state}
      end)
    end
  end

  defmodule Deep do
    def enabled?, do: Stub.get(:deep)
    def clock, do: Stub.get(:clock)
    def prepare, do: "1"

    def suspend("1", alarm) do
      Stub.tell({:suspend, alarm})
      Stub.next_suspend()
    end
  end

  defmodule Resume do
    def save(game, _send, _opts \\ []) do
      Stub.tell({:save, game})
      Stub.get(:save)
    end

    def discard, do: Stub.tell(:discard) && :ok
    def pending, do: Stub.get(:pending)
  end

  defmodule Signals do
    def signal(signal, pid) do
      Stub.tell({:signal, signal})
      Launcher.Kill.signal(signal, pid)
    end

    defdelegate alive?(pid), to: Launcher.Kill
  end

  @game %{system: "snes", rom: "/games/chrono.sfc", core: "/cores/snes9x.so"}

  setup do
    backlight =
      Path.join(System.tmp_dir!(), "launcher-sleep-#{System.unique_integer([:positive])}")

    File.write!(backlight, "1")
    Application.put_env(:mayonnaios, :backlight_brightness, backlight)

    Application.put_env(:mayonnaios, :programs, [
      %{name: "Game", path: System.find_executable("sleep"), args: ["60"], category: :apps}
    ])

    on_exit(fn ->
      Application.delete_env(:mayonnaios, :backlight_brightness)
      Application.delete_env(:mayonnaios, :programs)
      File.rm(backlight)
    end)

    {:ok, _} = Stub.start(self())
    {:ok, backlight: backlight}
  end

  defp start(opts \\ []) do
    test = self()

    start_supervised!(
      {Launcher,
       [
         device: "/nonexistent/event0",
         lid_switch: %{device: "lid", key: :sw_lid},
         deep_sleep: Deep,
         resume: Resume,
         signals: Signals,
         power_off_after: fn -> 120 end,
         power_state: fn -> :discharging end,
         battery: fn -> 80 end,
         settle_ms: 5,
         resume_delay_ms: 0,
         flush_saves: fn -> :ok end,
         sleep_log: fn event, fields -> Stub.tell({:log, event, fields}) end,
         poweroff: fn -> send(test, :poweroff) end
       ]
       |> Keyword.merge(opts)}
    )
  end

  # A real process, marked as a game the way `Game.program/2` marks one.
  defp start_game do
    :sys.replace_state(Launcher, fn state ->
      port =
        Port.open({:spawn_executable, System.find_executable("sleep")}, [
          :binary,
          :exit_status,
          args: ["60"]
        ])

      %{state | port: port, running: %{name: "Game", game: @game, commands: "/dev/null"}}
    end)

    pid = Launcher.os_pid()
    # A paused process outlives the port, and would hold the test's output open.
    on_exit(fn -> Launcher.Kill.signal("KILL", pid) end)
    pid
  end

  defp lid(value) do
    send(Launcher, {:input_event, "lid", [{:ev_sw, :sw_lid, value}]})
    Launcher.asleep?()
  end

  # What the timer would send, without waiting for it.
  defp check do
    send(Launcher, {:sleep_check, :sys.get_state(Launcher).sleep.token})
    Launcher.asleep?()
  end

  defp process_state(pid) do
    "/proc/#{pid}/stat" |> File.read!() |> String.split(") ") |> List.last() |> String.first()
  end

  test "closing the lid saves and pauses the game, opening it continues" do
    start()
    pid = start_game()

    assert lid(1)
    assert_received {:save, @game}
    assert_received {:signal, "STOP"}
    assert process_state(pid) == "T"

    refute lid(0)
    assert_received :discard
    assert_received {:signal, "CONT"}
    assert process_state(pid) != "T"
    assert Launcher.running?()
  end

  test "without a power-off time the game is paused but not saved" do
    start(power_off_after: fn -> nil end)
    start_game()

    lid(1)
    refute_received {:save, _}
    assert_received {:signal, "STOP"}
    assert :sys.get_state(Launcher).sleep.token == nil
  end

  test "powers off when the time is up, keeping the snapshot" do
    start()
    start_game()
    lid(1)

    Stub.set(clock: 119 * 60)
    check()
    refute_received :poweroff

    Stub.set(clock: 120 * 60)
    check()
    assert_received :poweroff
    refute_received :discard
    refute Launcher.running?()
  end

  test "powers off early when the battery is nearly empty" do
    start(battery: fn -> 5 end)
    lid(1)
    check()
    assert_received :poweroff
  end

  test "stays on while charging" do
    start(power_state: fn -> :charging end)
    lid(1)
    Stub.set(clock: 121 * 60)
    check()
    refute_received :poweroff
    assert Launcher.asleep?()
  end

  test "never powers off over an unsaved game" do
    Stub.set(save: {:error, :timeout})
    start()
    start_game()
    lid(1)
    Stub.set(clock: 121 * 60)

    assert capture_log(fn -> check() end) =~ "not saved"
    refute_received :poweroff
    assert Launcher.running?()
  end

  test "deep sleep wakes for the battery, then for the power-off" do
    start()
    Stub.set(deep: true, suspends: [%{woke: :alarm, seconds: 3600}])
    # The second suspend ends with the time used up.
    lid(1)
    assert_receive {:suspend, 3600}
    Stub.set(clock: 120 * 60)
    assert_receive :poweroff
    assert_received {:log, :sleep, [mode: :deep, power_off_after: 120]}
    assert_received {:log, :suspend, []}
    assert_received {:log, :resume, [slept: 3600, woke: :alarm]}
    assert_received {:log, :power_off, []}
  end

  test "a power-key wake turns the screen back on", %{backlight: backlight} do
    start(power_off_after: fn -> nil end)
    Stub.set(deep: true, suspends: [%{woke: :other, seconds: 2}])
    :ok = Launcher.sleep()
    assert_receive {:suspend, nil}
    refute Launcher.asleep?()
    assert_received {:log, :wake, [mode: :deep]}
    assert File.read!(backlight) == "1"
  end

  test "a wake with the lid closed goes back to sleep" do
    start(power_off_after: fn -> nil end, settle_ms: 20)
    Stub.set(deep: true, suspends: [%{woke: :other, seconds: 50}])
    lid(1)
    assert_receive {:suspend, nil}
    assert_receive {:suspend, nil}
    assert Launcher.asleep?()
  end

  test "deep sleep that does not work becomes light sleep" do
    start()
    failed = %{woke: :other, seconds: 0}
    Stub.set(deep: true, suspends: [failed, failed, failed])

    log =
      capture_log(fn ->
        lid(1)
        for _ <- 1..3, do: assert_receive({:suspend, _})
        refute_receive {:suspend, _}, 50
      end)

    assert log =~ "sleeping lightly"
    assert_received {:log, :light_instead, []}
    assert Launcher.asleep?()
    assert :sys.get_state(Launcher).sleep.mode == :light
  end

  test "closing the lid on a sleeping device keeps what waking has to undo" do
    start()
    :ok = Launcher.sleep()
    sleep = :sys.get_state(Launcher).sleep
    lid(1)
    assert :sys.get_state(Launcher).sleep == sleep
  end

  test "a snapshot whose core is gone starts nothing" do
    Stub.set(pending: {:ok, @game})

    log =
      capture_log(fn ->
        start()
        Process.sleep(20)
        refute Launcher.running?()
      end)

    assert log =~ "cannot continue"
  end
end
