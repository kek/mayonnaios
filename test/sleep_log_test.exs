defmodule MayonnaiOS.SleepLogTest do
  use ExUnit.Case, async: false

  alias MayonnaiOS.SleepLog

  setup do
    root = Path.join(System.tmp_dir!(), "sleep-log-#{System.unique_integer([:positive])}")
    stats = Path.join(root, "power/suspend_stats")
    File.mkdir_p!(stats)
    File.write!(Path.join(stats, "success"), "4\n")
    File.write!(Path.join(stats, "last_failed_dev"), "\n")
    Application.put_env(:mayonnaios, :sysfs_root, root)
    Application.put_env(:mayonnaios, :sleep_log_path, Path.join(root, "sleep.log"))

    on_exit(fn ->
      for key <- [:sysfs_root, :sleep_log_path], do: Application.delete_env(:mayonnaios, key)
      File.rm_rf!(root)
    end)

    {:ok, root: root}
  end

  test "appends a line per event, leaving out what is unknown" do
    assert SleepLog.note(:suspend) == :ok
    assert SleepLog.note(:resume, slept: 60, woke: :alarm, other: nil) == :ok

    assert [first, second] = SleepLog.path() |> File.read!() |> String.split("\n", trim: true)
    assert first =~ ~r/^\d{4}-\d\d-\d\dT[\d:]+Z suspend .*suspends=4$/
    assert second =~ " resume slept=60 woke=alarm "
    refute second =~ "other="
    refute second =~ "failed_dev="
  end

  test "keeps one old file when it grows too large" do
    File.write!(SleepLog.path(), String.duplicate("x", 128 * 1024 + 1))
    SleepLog.note(:sleep)
    assert File.stat!(SleepLog.path() <> ".1").size == 128 * 1024 + 1
    assert SleepLog.path() |> File.read!() |> String.split("\n", trim: true) |> length() == 1
  end

  test "a log that cannot be written does not stop a sleep", %{root: root} do
    Application.put_env(:mayonnaios, :sleep_log_path, Path.join(root, "missing/sleep.log"))
    assert SleepLog.note(:sleep) == :ok
  end
end
