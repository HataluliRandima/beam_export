defmodule BeamExport.JSON do
  @moduledoc false
  # A small JSON encoder for NDJSON exports, with BeamExport's value rules:
  #
  #   * nil -> null; booleans; integers; floats (shortest exact form)
  #   * strings (must be valid UTF-8) and atoms -> strings
  #   * Decimal -> string in plain notation, so no precision is lost to consumers
  #     that parse JSON numbers as floats
  #   * Date/Time/NaiveDateTime/DateTime -> ISO 8601 strings
  #   * other structs implementing String.Chars -> strings
  #   * lists -> arrays; maps with atom or string keys -> objects (recursively)
  #   * tuples, pids, other structs, maps with other keys -> BeamExport.EncodeError
  #
  # It exists so NDJSON works on every supported Elixir version (the built-in JSON
  # module needs Elixir 1.18) without adding a dependency.

  alias BeamExport.EncodeError

  @spec encode(term()) :: iodata()
  def encode(nil), do: "null"
  def encode(true), do: "true"
  def encode(false), do: "false"
  def encode(value) when is_integer(value), do: Integer.to_string(value)
  def encode(value) when is_float(value), do: Float.to_string(value)
  def encode(value) when is_binary(value), do: string(value)
  def encode(value) when is_atom(value), do: string(Atom.to_string(value))
  def encode(value) when is_list(value), do: array(value)

  def encode(%Date{} = value), do: string(Date.to_iso8601(value))
  def encode(%Time{} = value), do: string(Time.to_iso8601(value))
  def encode(%NaiveDateTime{} = value), do: string(NaiveDateTime.to_iso8601(value))
  def encode(%DateTime{} = value), do: string(DateTime.to_iso8601(value))

  if Code.ensure_loaded?(Decimal) do
    def encode(%Decimal{} = value),
      # Full name: an alias would be unused when Decimal is not installed.
      do: string(BeamExport.CSV.Formatter.format(value, sanitize_formulas: false))
  end

  def encode(%module{} = struct) do
    if String.Chars.impl_for(struct) do
      string(to_string(struct))
    else
      raise EncodeError, reason: {:unsupported_value, "struct #{inspect(module)}"}
    end
  end

  def encode(value) when is_map(value), do: object(value)

  def encode(other) do
    raise EncodeError, reason: {:unsupported_value, BeamExport.Ecto.type_name(other)}
  end

  @doc "Encodes a JSON string. Raises EncodeError for invalid UTF-8."
  def string(value) do
    unless String.valid?(value) do
      raise EncodeError, reason: {:invalid_text, "invalid UTF-8"}
    end

    if needs_escape?(value), do: [?", escape(value, []), ?"], else: [?", value, ?"]
  end

  defp array([]), do: "[]"

  defp array([first | rest]), do: [?[, encode(first) | array_rest(rest)]

  defp array_rest([]), do: [?]]
  defp array_rest([value | rest]), do: [?,, encode(value) | array_rest(rest)]

  defp object(map) when map_size(map) == 0, do: "{}"

  defp object(map) do
    [first | rest] = Enum.map(map, fn {key, value} -> [key(key), ?:, encode(value)] end)
    [?{, first, Enum.map(rest, &[?,, &1]), ?}]
  end

  defp key(key) when is_binary(key), do: string(key)

  defp key(key) when is_atom(key) and key not in [nil, true, false],
    do: string(Atom.to_string(key))

  defp key(key) do
    raise EncodeError,
      reason: {:unsupported_value, "map with #{BeamExport.Ecto.type_name(key)} keys"}
  end

  defp needs_escape?(<<>>), do: false
  defp needs_escape?(<<byte, _::binary>>) when byte < 0x20 or byte == ?" or byte == ?\\, do: true
  defp needs_escape?(<<_byte, rest::binary>>), do: needs_escape?(rest)

  defp escape(<<>>, acc), do: :lists.reverse(acc)
  defp escape(<<?", rest::binary>>, acc), do: escape(rest, ["\\\"" | acc])
  defp escape(<<?\\, rest::binary>>, acc), do: escape(rest, ["\\\\" | acc])
  defp escape(<<?\n, rest::binary>>, acc), do: escape(rest, ["\\n" | acc])
  defp escape(<<?\r, rest::binary>>, acc), do: escape(rest, ["\\r" | acc])
  defp escape(<<?\t, rest::binary>>, acc), do: escape(rest, ["\\t" | acc])
  defp escape(<<?\b, rest::binary>>, acc), do: escape(rest, ["\\b" | acc])
  defp escape(<<?\f, rest::binary>>, acc), do: escape(rest, ["\\f" | acc])

  defp escape(<<byte, rest::binary>>, acc) when byte < 0x20 do
    hex = byte |> Integer.to_string(16) |> String.pad_leading(4, "0")
    escape(rest, ["\\u" <> hex | acc])
  end

  defp escape(<<byte, rest::binary>>, acc), do: escape(rest, [byte | acc])
end
