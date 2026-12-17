///|
fn lzw_decode(
  blocked : Array[Byte],
  min_code_size : Int32,
  expected : Int32,
) -> Array[Byte]? {
  let raw : Array[Byte] = []
  let mut pos = 0
  while pos < blocked.length() {
    let n = blocked[pos].to_int()
    pos += 1
    if n == 0 {
      return lzw_decode_raw(raw, min_code_size, expected)
    }
    if pos + n > blocked.length() {
      return None
    }
    for j in 0..<n {
      raw.push(blocked[pos + j])
    }
    pos += n
  }
  None
}

///|
fn lzw_roundtrip(data : Array[Byte], mcs : Int32) -> Bool {
  let enc = lzw_encode(data, mcs)
  match lzw_decode(enc, mcs, data.length()) {
    Some(dec) => {
      if dec.length() != data.length() {
        return false
      }
      for i in 0..<data.length() {
        if dec[i] != data[i] {
          return false
        }
      }
      true
    }
    None => false
  }
}

///|
fn lzw_pseudo_random(len : Int32, mcs : Int32, seed : Int32) -> Array[Byte] {
  let out : Array[Byte] = []
  let mask = (1 << mcs) - 1
  let mut state = seed & 0xffff
  for _ in 0..<len {
    state = (state * 1103 + 12345) & 0xffff
    out.push(((state >> 4) & mask).to_byte())
  }
  out
}

///|
test "lzw roundtrip empty" {
  for mcs in 2..<=8 {
    assert_true(lzw_roundtrip([], mcs))
  }
}

///|
test "lzw roundtrip single pixel" {
  for mcs in 2..<=8 {
    let data = [((1 << mcs) - 1).to_byte()]
    assert_true(lzw_roundtrip(data, mcs))
  }
}

///|
test "lzw roundtrip uniform fill" {
  for mcs in 2..<=8 {
    let data = Array::make(5000, b'\x01')
    assert_true(lzw_roundtrip(data, mcs))
  }
}

///|
test "lzw roundtrip alternating stripes" {
  for mcs in 2..<=8 {
    let data = Array::make(4096, b'\x00')
    for i in 0..<data.length() {
      data[i] = ((i % 2) << (mcs - 1)).to_byte()
    }
    assert_true(lzw_roundtrip(data, mcs))
  }
}

///|
test "lzw roundtrip pseudo random" {
  for mcs in 2..<=8 {
    let data = lzw_pseudo_random(20000, mcs, 17 + mcs)
    assert_true(lzw_roundtrip(data, mcs))
  }
}

///|
test "lzw dictionary overflow resets cleanly" {
  let data = lzw_pseudo_random(60000, 8, 4242)
  let enc = lzw_encode(data, 8)
  let dec = lzw_decode(enc, 8, data.length())
  assert_true(dec is Some(_))
  match dec {
    Some(dec) => {
      assert_eq(dec.length(), data.length())
      let mut same = true
      for i in 0..<data.length() {
        if dec[i] != data[i] {
          same = false
        }
      }
      assert_true(same)
    }
    None => ()
  }
}

///|
test "lzw min code size 7 smaller than 8 for 100 colors" {
  let data : Array[Byte] = []
  let mut state = 12345
  for _ in 0..<50000 {
    state = (state * 1103 + 12345) & 0xffff
    data.push(((state >> 4) % 100).to_byte())
  }
  let enc7 = lzw_encode(data, 7)
  let enc8 = lzw_encode(data, 8)
  assert_true(enc7.length() < enc8.length())
  assert_true(lzw_roundtrip(data, 7))
}

///|
test "lzw decode rejects corrupt stream" {
  let data = lzw_pseudo_random(1000, 8, 5)
  let enc = lzw_encode(data, 8)
  let trunc : Array[Byte] = []
  for i in 0..<(enc.length() - 2) {
    trunc.push(enc[i])
  }
  assert_true(lzw_decode(trunc, 8, data.length()) is None)
  assert_true(lzw_decode(enc, 8, data.length() + 1) is None)
  assert_true(lzw_decode(enc, 8, data.length() - 1) is None)
}
