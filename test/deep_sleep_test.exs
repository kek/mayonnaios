defmodule MayonnaiOS.DeepSleepTest do
  use ExUnit.Case, async: false

  alias MayonnaiOS.{DeepSleep, PowerOffAfter}

  setup do
    root = Path.join(System.tmp_dir!(), "deep-sleep-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(root, "power"))
    File.mkdir_p!(Path.join(root, "class/rtc/rtc0"))
    Application.put_env(:mayonnaios, :sysfs_root, root)
    Application.put_env(:mayonnaios, :deep_sleep_path, Path.join(root, "setting"))
    Application.put_env(:mayonnaios, :power_off_after_path, Path.join(root, "after"))

    on_exit(fn ->
      for key <- [:sysfs_root, :deep_sleep_path, :power_off_after_path],
          do: Application.delete_env(:mayonnaios, key)

      File.rm_rf!(root)
    end)

    {:ok, root: root}
  end

  defp modes(root, text), do: File.write!(Path.join(root, "power/mem_sleep"), text)

  test "is available only where the kernel offers it", %{root: root} do
    refute DeepSleep.available?()
    modes(root, "[s2idle]\n")
    refute DeepSleep.available?()
    modes(root, "s2idle [deep]\n")
    assert DeepSleep.available?()
  end

  test "is off by default, and off without the boot firmware for it", %{root: root} do
    modes(root, "s2idle [deep]\n")
    refute DeepSleep.enabled?()
    assert DeepSleep.toggle() == {:ok, true}
    assert DeepSleep.enabled?()

    modes(root, "[s2idle]\n")
    refute DeepSleep.enabled?()
  end

  test "suspends with an alarm and the wakeup count it was given", %{root: root} do
    modes(root, "s2idle [deep]\n")
    File.write!(Path.join(root, "power/wakeup_count"), "7\n")
    File.write!(Path.join(root, "class/rtc/rtc0/since_epoch"), "1000\n")

    assert DeepSleep.prepare() == "7"
    assert DeepSleep.suspend("7", 60) == %{woke: :other, seconds: 0}
    assert File.read!(Path.join(root, "power/state")) == "mem"
    assert File.read!(Path.join(root, "power/mem_sleep")) == "deep"
    # Cleared again afterwards, so it cannot wake a later sleep.
    assert File.read!(Path.join(root, "class/rtc/rtc0/wakealarm")) == "0"
  end

  test "does not suspend while a wakeup is being handled", %{root: root} do
    assert DeepSleep.prepare() == nil
    assert DeepSleep.suspend(nil, nil) == %{woke: :other, seconds: 0}
    refute File.exists?(Path.join(root, "power/state"))
  end

  test "the power-off time is off by default and cycles" do
    assert PowerOffAfter.minutes() == nil
    assert PowerOffAfter.cycle() == {:ok, 30}
    assert PowerOffAfter.minutes() == 30
    assert PowerOffAfter.cycle() == {:ok, 120}
    assert PowerOffAfter.cycle() == {:ok, 480}
    assert PowerOffAfter.cycle() == {:ok, nil}
    assert Enum.map([nil, 30, 120], &PowerOffAfter.label/1) == ["off", "30 min", "2 h"]
  end
end
