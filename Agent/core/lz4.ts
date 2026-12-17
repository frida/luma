const COMPRESSION_LZ4_RAW = 0x101;
const HASH_TABLE_SIZE = 4 << 16;

export interface Lz4Encoder {
    encode(block: NativePointer, room: number, data: NativePointer, size: number): number;
}

export function createLz4Encoder(): Lz4Encoder {
    return (Process.platform === "darwin") ? new CompressionLibraryEncoder() : new BundledEncoder();
}

class CompressionLibraryEncoder implements Lz4Encoder {
    #scratch: NativePointer;
    #encode: NativeFunction<number | UInt64, [NativePointer, number, NativePointer, number, NativePointer, number]>;

    constructor() {
        const compression = Module.load("/usr/lib/libcompression.dylib");
        const scratchSize = new NativeFunction(compression.getExportByName("compression_encode_scratch_buffer_size"), "size_t", ["int"]);
        this.#scratch = Memory.alloc(Number(scratchSize(COMPRESSION_LZ4_RAW)));
        this.#encode = new NativeFunction(compression.getExportByName("compression_encode_buffer"), "size_t",
            ["pointer", "size_t", "pointer", "size_t", "pointer", "int"]);
    }

    encode(block: NativePointer, room: number, data: NativePointer, size: number): number {
        return Number(this.#encode(block, room, data, size, this.#scratch, COMPRESSION_LZ4_RAW));
    }
}

class BundledEncoder implements Lz4Encoder {
    #module = new CModule(encoderSource);
    #hashTable = Memory.alloc(HASH_TABLE_SIZE);
    #encode = new NativeFunction(this.#module.lz4_encode, "size_t", ["pointer", "pointer", "size_t", "pointer"]);

    encode(block: NativePointer, room: number, data: NativePointer, size: number): number {
        return Number(this.#encode(block, data, size, this.#hashTable));
    }
}

const encoderSource = `#include <glib.h>
#include <string.h>

#define HASH_LOG 16
#define MIN_MATCH 4
#define LAST_LITERALS 5
#define MATCH_FIND_LIMIT 12
#define MAX_DISTANCE 65535
#define SKIP_TRIGGER 6

static guint32 read_u32 (const guint8 * p);
static guint32 hash_of (guint32 sequence);
static guint8 * put_length (guint8 * op, gsize length);

gsize
lz4_encode (guint8 * block,
            const guint8 * data,
            gsize size,
            guint32 * hash_table)
{
  const guint8 * end = data + size;
  const guint8 * match_find_limit = end - MATCH_FIND_LIMIT;
  const guint8 * match_end_limit = end - LAST_LITERALS;
  const guint8 * anchor = data;
  const guint8 * ip = data + 1;
  guint8 * op = block;

  memset (hash_table, 0, sizeof (guint32) << HASH_LOG);

  guint misses = 0;
  while (size > MATCH_FIND_LIMIT && ip < match_find_limit)
  {
    guint32 sequence = read_u32 (ip);
    guint32 * slot = &hash_table[hash_of (sequence)];
    const guint8 * candidate = data + *slot;
    *slot = ip - data;

    if (candidate >= ip || ip - candidate > MAX_DISTANCE || read_u32 (candidate) != sequence)
    {
      ip += 1 + (misses++ >> SKIP_TRIGGER);
      continue;
    }
    misses = 0;

    while (ip > anchor && candidate > data && ip[-1] == candidate[-1])
    {
      ip--;
      candidate--;
    }

    const guint8 * match_end = ip + MIN_MATCH;
    const guint8 * candidate_end = candidate + MIN_MATCH;
    while (match_end < match_end_limit && *match_end == *candidate_end)
    {
      match_end++;
      candidate_end++;
    }

    gsize literal_length = ip - anchor;
    gsize match_length = match_end - ip - MIN_MATCH;
    guint16 distance = ip - candidate;

    guint8 * token = op++;
    *token = MIN (literal_length, 15) << 4 | MIN (match_length, 15);
    if (literal_length >= 15)
      op = put_length (op, literal_length - 15);
    memcpy (op, anchor, literal_length);
    op += literal_length;
    *op++ = distance & 0xff;
    *op++ = distance >> 8;
    if (match_length >= 15)
      op = put_length (op, match_length - 15);

    ip = match_end;
    anchor = ip;
  }

  gsize literal_length = end - anchor;
  *op++ = MIN (literal_length, 15) << 4;
  if (literal_length >= 15)
    op = put_length (op, literal_length - 15);
  memcpy (op, anchor, literal_length);
  op += literal_length;

  return op - block;
}

static guint32
read_u32 (const guint8 * p)
{
  guint32 value;
  memcpy (&value, p, sizeof (value));
  return value;
}

static guint32
hash_of (guint32 sequence)
{
  return (sequence * 2654435761U) >> (32 - HASH_LOG);
}

static guint8 *
put_length (guint8 * op,
            gsize length)
{
  for (; length >= 255; length -= 255)
    *op++ = 255;
  *op++ = length;
  return op;
}
`;
