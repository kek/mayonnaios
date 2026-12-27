defmodule MayonnaiOS.Setting do
  @moduledoc """
  One small choice in one small file on the writable partition.

  Written to a temporary file and renamed, so a power cut leaves either the
  old choice or the new one and never half of one.
  """

  @doc "The stored text without surrounding whitespace, or `nil`."
  @spec read(String.t()) :: String.t() | nil
  def read(path) do
    case File.read(path) do
      {:ok, value} -> String.trim(value)
      {:error, _reason} -> nil
    end
  end

  @spec write(String.t(), String.t()) :: :ok | {:error, File.posix()}
  def write(path, value) do
    temporary = path <> ".tmp"

    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(temporary, value <> "\n"),
         :ok <- File.rename(temporary, path) do
      :ok
    else
      {:error, _reason} = error ->
        File.rm(temporary)
        error
    end
  end
end
