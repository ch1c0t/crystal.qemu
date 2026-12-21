def copy_file(
  source_path : String,
  guest_path : String,
  chunk_size : Int32 = 48 * 1024
) : Int64
  raise ArgumentError.new("Chunk size must be positive") if chunk_size <= 0

  File.open(source_path, "rb") do |source|
    UNIXSocket.open(@socket_path) do |socket|
      synchronize(socket)
      handle = open_stream_file(socket, guest_path, "wb")
      copy_guest_file(socket, handle, source, chunk_size)
    end
  end
rescue error : IO::Error
  raise "Cannot copy file through QEMU Guest Agent at #{@socket_path}: #{error.message}"
end

private def copy_guest_file(
  socket : UNIXSocket,
  handle : Int64,
  source : File,
  chunk_size : Int32
) : Int64
  result = begin
    write_guest_file(socket, handle, source, chunk_size)
  rescue error
    begin
      close_guest_file(socket, handle)
    rescue
    end
    raise error
  end
  close_guest_file(socket, handle)
  result
end

private def write_guest_file(
  socket : UNIXSocket,
  handle : Int64,
  source : File,
  chunk_size : Int32
) : Int64
  buffer = Bytes.new(chunk_size)
  total = 0_i64

  loop do
    count = source.read(buffer)
    break if count == 0
    encoded = Base64.strict_encode(String.new(buffer[0, count]))
    response = request(socket, "guest-file-write", {
      "handle" => JSON::Any.new(handle),
      "buf-b64" => JSON::Any.new(encoded),
      "count" => JSON::Any.new(count),
    }).as_h
    written = response["count"].as_i
    raise "QEMU Guest Agent wrote #{written} of #{count} bytes" unless written == count
    total += written.to_i64
  end

  total
end

private def close_guest_file(socket : UNIXSocket, handle : Int64) : Nil
  request(socket, "guest-file-close", {"handle" => JSON::Any.new(handle)})
  nil
end
