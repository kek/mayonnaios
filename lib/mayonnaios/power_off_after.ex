defmodule MayonnaiOS.PowerOffAfter do
  @moduledoc """
  How long the device may sleep before it switches itself off.

  Off by default. With a time chosen, a RetroArch game is snapshotted as the
  device goes to sleep (`MayonnaiOS.Resume`), and the next boot continues it.

  Independent of `MayonnaiOS.DeepSleep`: that setting decides how the device
  sleeps, this one decides for how long. With both on, deep sleep covers the
  first hours and this ends it.
  """

  alias MayonnaiOS.Setting

  @default_path "/root/.config/mayonnaios/power_off_after"

  # Minutes, in the order the System row cycles through them.
  @choices [nil, 30, 120, 480]

  @spec path() :: String.t()
  def path, do: Application.get_env(:mayonnaios, :power_off_after_path, @default_path)

  @doc "Minutes asleep before powering off, or `nil` for never."
  @spec minutes() :: pos_integer() | nil
  def minutes do
    stored = Setting.read(path())
    Enum.find(@choices, &(encode(&1) == stored))
  end

  @doc "Persist the next choice and return it."
  @spec cycle() :: {:ok, pos_integer() | nil} | {:error, File.posix()}
  def cycle do
    index = Enum.find_index(@choices, &(&1 == minutes()))
    next = Enum.at(@choices, rem(index + 1, length(@choices)))

    with :ok <- Setting.write(path(), encode(next)), do: {:ok, next}
  end

  @spec label(pos_integer() | nil) :: String.t()
  def label(nil), do: "off"
  def label(minutes) when minutes < 60, do: "#{minutes} min"
  def label(minutes), do: "#{div(minutes, 60)} h"

  defp encode(nil), do: "off"
  defp encode(minutes), do: Integer.to_string(minutes)
end
