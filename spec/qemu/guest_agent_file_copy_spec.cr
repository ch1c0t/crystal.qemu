require "spec"
require "../../src/qemu"

class FakeGuestAgentFileServer
  getter requests = [] of String
  getter written = IO::Memory.new
  getter guest_path : String?
  getter mode : String?
  getter closed = false

  def initialize(@path : String, @short_write = false)
    @done = Channel(Nil).new
    @server = UNIXServer.new(@path)
    spawn do
      socket = @server.accept
      begin
        while line = socket.gets
          request = JSON.parse(line)
          @requests << request["execute"].as_s
          socket.puts(response_for(request).to_json)
        end
      ensure
        socket.close
        @done.send(nil)
      end
    end
  end

  def finish : Nil
    @done.receive
    @server.close
  end

  private def response_for(request : JSON::Any) : Hash(String, JSON::Any)
    command = request["execute"].as_s
    args = request["arguments"]?.try(&.as_h) || {} of String => JSON::Any
    result = case command
    when "guest-sync"
      args["id"]
    when "guest-file-open"
      @guest_path = args["path"].as_s
      @mode = args["mode"].as_s
      JSON::Any.new(101_i64)
    when "guest-file-write"
      bytes = Base64.decode_string(args["buf-b64"].as_s)
      @written.write(bytes.to_slice)
      count = args["count"].as_i
      count -= 1 if @short_write
      JSON::Any.new({"count" => JSON::Any.new(count)})
    when "guest-file-close"
      @closed = true
      JSON::Any.new(nil)
    else
      raise "Unexpected QGA request: #{command}"
    end
    {"return" => result}
  end
end

describe QEMU::GuestAgent do
  it "copies binary files in chunks and closes the guest file" do
    path = File.join(Dir.tempdir, "qga-copy-#{Process.pid}.sock")
    server = FakeGuestAgentFileServer.new(path)
    data = Bytes[0, 1, 2, 253, 254, 255, 128, 65, 0]

    begin
      File.tempfile("qga-copy") do |source|
        source.write(data)
        source.flush
        size = QEMU::GuestAgent.new(path).copy_file(source.path, "/usr/bin/cmdd", 4)
        size.should eq(data.size.to_i64)
      end

      server.written.to_slice.should eq(data)
      server.guest_path.should eq("/usr/bin/cmdd")
      server.mode.should eq("wb")
      server.requests.count("guest-file-write").should eq(3)
      server.closed.should be_true
    ensure
      server.finish
      File.delete(path) if File.exists?(path)
    end
  end

  it "closes the guest file when QGA reports a short write" do
    path = File.join(Dir.tempdir, "qga-short-#{Process.pid}.sock")
    server = FakeGuestAgentFileServer.new(path, true)

    begin
      File.tempfile("qga-short") do |source|
        source.print("binary")
        source.flush
        error = expect_raises(Exception) do
          QEMU::GuestAgent.new(path).copy_file(source.path, "/tmp/cmdd")
        end
        (error.message || "").should contain("wrote")
      end
      server.requests.should contain("guest-file-close")
      server.closed.should be_true
    ensure
      server.finish
      File.delete(path) if File.exists?(path)
    end
  end

  it "rejects non-positive chunk sizes before opening the source" do
    expect_raises(ArgumentError, "Chunk size must be positive") do
      QEMU::GuestAgent.new("/missing.sock").copy_file("/missing", "/tmp/file", 0)
    end
  end
end
