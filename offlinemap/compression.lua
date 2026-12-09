local _ = require("offlinemap/i18n")
local Compression = {}
local MAX_BYTES = 4 * 1024 * 1024
local function check(condition, message, ...)
    if not condition then error(_.format(message, ...), 0) end
end

function Compression.unpack(data)
    check(#data <= MAX_BYTES, "Tile exceeds the 4 MiB limit.")
    if data:sub(1, 2) ~= "\31\139" then return data end
    local ffi = require("ffi")
    -- KOReader's ffi/zlib wrapper only exposes zlib streams, not gzip.
    -- Use its bundled libz with a bounded output buffer for gzip input.
    if not Compression.zlib then
        ffi.cdef[[
            typedef struct {
                const unsigned char *next_in; unsigned int avail_in; unsigned long total_in;
                unsigned char *next_out; unsigned int avail_out; unsigned long total_out;
                char *msg; void *state;
                void *(*zalloc)(void *, unsigned int, unsigned int);
                void (*zfree)(void *, void *); void *opaque;
                int data_type; unsigned long adler; unsigned long reserved;
            } offlinemap_zstream;
            const char *zlibVersion(void);
            int inflateInit2_(offlinemap_zstream *, int, const char *, int);
            int inflate(offlinemap_zstream *, int);
            int inflateEnd(offlinemap_zstream *);
        ]]
        Compression.zlib = ffi.loadlib("z", 1)
    end
    local z = Compression.zlib
    -- Gzip stores the uncompressed size in its trailer. Bound and verify it,
    -- instead of allocating a 4 MiB buffer for every small tile.
    check(#data >= 18, "Invalid gzip header or trailer.")
    local a, b, c, d = data:byte(-4, -1)
    local expected = a + b*256 + c*65536 + d*16777216
    check(expected <= MAX_BYTES, "Decompressed tile exceeds the 4 MiB limit.")
    local output = ffi.new("unsigned char[?]", expected + 1)
    local stream = ffi.new("offlinemap_zstream[1]")
    stream[0].next_in, stream[0].avail_in = ffi.cast("const unsigned char *", data), #data
    stream[0].next_out, stream[0].avail_out = output, expected + 1
    check(z.inflateInit2_(stream, 31, z.zlibVersion(), ffi.sizeof(stream[0])) == 0, "Cannot initialize gzip decompression.")
    local result = z.inflate(stream, 4) -- Z_FINISH
    local length, remaining = tonumber(stream[0].total_out), stream[0].avail_in
    z.inflateEnd(stream)
    check(result == 1 and length == expected and remaining == 0, "Gzip decompression failed: corrupt, incomplete or unsupported stream.")
    return ffi.string(output, length)
end

return Compression
