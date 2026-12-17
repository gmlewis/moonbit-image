// GIF LZW codec: LSB-first variable-width codes, max 12 bits, GIF sub-blocks.

///|
const LZW_MAX_TABLE : Int32 = 4096

///|
const LZW_HASH_SIZE : Int32 = 16384

///|
const LZW_HASH_MASK : Int32 = LZW_HASH_SIZE - 1

///|
fn lzw_hash(key : Int32) -> Int32 {
  ((key >> 12) ^ key) & LZW_HASH_MASK
}

///|
priv struct LzwBitWriter {
  raw : Array[Byte]
  mut bits : Int32
  mut nbits : Int32
}

///|
fn LzwBitWriter::new() -> LzwBitWriter {
  { raw: [], bits: 0, nbits: 0, }
}

///|
fn LzwBitWriter::write_code(
  self : LzwBitWriter,
  code : Int32,
  width : Int32,
) -> Unit {
  self.bits = self.bits | (code << self.nbits)
  self.nbits += width
  while self.nbits >= 8 {
    self.raw.push((self.bits & 0xff).to_byte())
    self.bits = self.bits >> 8
    self.nbits -= 8
  }
}

///|
fn LzwBitWriter::flush(self : LzwBitWriter) -> Unit {
  if self.nbits > 0 {
    self.raw.push((self.bits & 0xff).to_byte())
    self.bits = 0
    self.nbits = 0
  }
}

///|
priv struct LzwBitReader {
  data : Array[Byte]
  mut pos : Int32
  mut bits : Int32
  mut nbits : Int32
}

///|
fn LzwBitReader::new(data : Array[Byte]) -> LzwBitReader {
  { data, pos: 0, bits: 0, nbits: 0, }
}

///|
fn LzwBitReader::read_code(self : LzwBitReader, width : Int32) -> Int32? {
  while self.nbits < width {
    if self.pos >= self.data.length() {
      return None
    }
    self.bits = self.bits | (self.data[self.pos].to_int() << self.nbits)
    self.pos += 1
    self.nbits += 8
  }
  let mask = (1 << width) - 1
  let code = self.bits & mask
  self.bits = self.bits >> width
  self.nbits -= width
  Some(code)
}

///|
/// Encode palette indices with GIF LZW and wrap the result in GIF sub-blocks
/// (each at most 255 bytes) terminated by a 0x00 block terminator.
fn lzw_encode(indices : Array[Byte], min_code_size : Int32) -> Array[Byte] {
  let mcs = if min_code_size < 2 {
    2
  } else if min_code_size > 8 {
    8
  } else {
    min_code_size
  }
  let clear_code = 1 << mcs
  let eoi_code = clear_code + 1
  let mut width = mcs + 1
  let mut overflow = 1 << width
  let mut hi = eoi_code
  let keys : FixedArray[Int32] = FixedArray::make(LZW_HASH_SIZE, -1)
  let vals : FixedArray[Int32] = FixedArray::make(LZW_HASH_SIZE, 0)
  let stamps : FixedArray[Int32] = FixedArray::make(LZW_HASH_SIZE, 0)
  let mut gen = 1
  let writer = LzwBitWriter::new()
  writer.write_code(clear_code, width)
  if indices.length() == 0 {
    writer.write_code(eoi_code, width)
  } else {
    let mut code = indices[0].to_int()
    let mut i = 1
    while i < indices.length() {
      let lit = indices[i].to_int()
      let key = (code << 8) | lit
      let hash = lzw_hash(key)
      let mut h = hash
      let mut found = -1
      while stamps[h] == gen {
        if keys[h] == key {
          found = vals[h]
          break
        }
        h = (h + 1) & LZW_HASH_MASK
      }
      if found >= 0 {
        code = found
      } else {
        writer.write_code(code, width)
        code = lit
        hi += 1
        if hi == overflow {
          if width < 12 {
            width += 1
            overflow = overflow << 1
          }
        }
        if hi == LZW_MAX_TABLE - 1 {
          writer.write_code(clear_code, width)
          width = mcs + 1
          overflow = 1 << width
          hi = eoi_code
          gen += 1
          if gen == 0x7fffffff {
            for k in 0..<LZW_HASH_SIZE {
              stamps[k] = 0
            }
            gen = 1
          }
        } else {
          keys[h] = key
          vals[h] = hi
          stamps[h] = gen
        }
      }
      i += 1
    }
    writer.write_code(code, width)
    hi += 1
    if hi == overflow {
      if width < 12 {
        width += 1
        overflow = overflow << 1
      }
    }
    if hi == LZW_MAX_TABLE - 1 {
      writer.write_code(clear_code, width)
      width = mcs + 1
    }
    writer.write_code(eoi_code, width)
  }
  writer.flush()
  let raw = writer.raw
  let blocked : Array[Byte] = []
  let mut off = 0
  while off < raw.length() {
    let remain = raw.length() - off
    let n = if remain > 255 { 255 } else { remain }
    blocked.push(n.to_byte())
    for j in 0..<n {
      blocked.push(raw[off + j])
    }
    off += n
  }
  blocked.push(b'\x00')
  blocked
}

///|
/// Decode raw (de-blocked) GIF LZW bytes into exactly `expected` palette
/// indices. Returns None on malformed or truncated input.
fn lzw_decode_raw(
  raw : Array[Byte],
  min_code_size : Int32,
  expected : Int32,
) -> Array[Byte]? {
  if min_code_size < 2 || min_code_size > 8 || expected < 0 {
    return None
  }
  let mcs = min_code_size
  let clear_code = 1 << mcs
  let eoi_code = clear_code + 1
  let mut width = mcs + 1
  let mut overflow = 1 << width
  let mut hi = eoi_code
  let mut last = -1
  let prefix : FixedArray[Int32] = FixedArray::make(LZW_MAX_TABLE, 0)
  let suffix : FixedArray[Byte] = FixedArray::make(LZW_MAX_TABLE, b'\x00')
  let stack : FixedArray[Byte] = FixedArray::make(LZW_MAX_TABLE + 1, b'\x00')
  let out : Array[Byte] = Array(capacity=expected)
  let reader = LzwBitReader::new(raw)
  let mut done = false
  while !done {
    let code = match reader.read_code(width) {
      Some(c) => c
      None => return None
    }
    if code < clear_code {
      out.push(code.to_byte())
      if out.length() > expected {
        return None
      }
      if last >= 0 {
        suffix[hi] = code.to_byte()
        prefix[hi] = last
      }
    } else if code == clear_code {
      width = mcs + 1
      hi = eoi_code
      overflow = 1 << width
      last = -1
      continue
    } else if code == eoi_code {
      done = true
      break
    } else if code <= hi {
      if code == hi && last < 0 {
        return None
      }
      let mut sp = 0
      let mut c = code
      if code == hi {
        let mut fc = last
        while fc >= clear_code {
          fc = prefix[fc]
        }
        stack[sp] = fc.to_byte()
        sp += 1
        c = last
      }
      while c >= clear_code {
        if sp >= LZW_MAX_TABLE || c >= LZW_MAX_TABLE {
          return None
        }
        stack[sp] = suffix[c]
        sp += 1
        c = prefix[c]
      }
      if sp >= LZW_MAX_TABLE + 1 {
        return None
      }
      stack[sp] = c.to_byte()
      sp += 1
      let mut k = sp - 1
      while k >= 0 {
        out.push(stack[k])
        if out.length() > expected {
          return None
        }
        k -= 1
      }
      if last >= 0 {
        if hi >= LZW_MAX_TABLE {
          return None
        }
        suffix[hi] = c.to_byte()
        prefix[hi] = last
      }
    } else {
      return None
    }
    last = code
    hi += 1
    if hi >= overflow {
      if hi > overflow {
        return None
      }
      if width == 12 {
        last = -1
        hi -= 1
      } else {
        width += 1
        overflow = overflow << 1
      }
    }
  }
  if out.length() != expected {
    return None
  }
  Some(out)
}
