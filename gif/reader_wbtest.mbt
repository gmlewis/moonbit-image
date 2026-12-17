///|
fn synthetic_gif_bytes(
  header : Array[Byte],
  interlaced : Bool,
  stored : Array[Byte],
  w : Int32,
  h : Int32,
  mcs : Int32,
) -> Array[Byte] {
  let out : Array[Byte] = []
  for c in header {
    out.push(c)
  }
  push_u16_le(out, w)
  push_u16_le(out, h)
  out.push(b'\x82')
  out.push(b'\x00')
  out.push(b'\x00')
  for i in 0..<8 {
    let v = (i * 30).to_byte()
    out.push(v)
    out.push(v)
    out.push(v)
  }
  out.push(b'\x2c')
  push_u16_le(out, 0)
  push_u16_le(out, 0)
  push_u16_le(out, w)
  push_u16_le(out, h)
  out.push(if interlaced { b'\x40' } else { b'\x00' })
  out.push(mcs.to_byte())
  let data = lzw_encode(stored, mcs)
  for i in 0..<data.length() {
    out.push(data[i])
  }
  out.push(b'\x3b')
  out
}

///|
fn decode_synthetic(bytes : Array[Byte]) -> GIF {
  let reader = @io.Buffer::from_slice(@io.Slice::new(bytes))
  let (g, err) = decode_all(reader)
  match err {
    Some(e) => {
      let _ = e
      abort("synthetic decode failed")
    }
    None => g
  }
}

///|
test "reader deinterlaces synthetic frame" {
  let w = 4
  let h = 8
  let stored : Array[Byte] = []
  for row in [0, 4, 2, 6, 1, 3, 5, 7] {
    for _ in 0..<w {
      stored.push(row.to_byte())
    }
  }
  let bytes = synthetic_gif_bytes(
    [b'G', b'I', b'F', b'8', b'9', b'a'],
    true,
    stored,
    w,
    h,
    3,
  )
  let g = decode_synthetic(bytes)
  assert_eq(g.image.length(), 1)
  let frame = g.image[0]
  assert_true(frame.rect == @image.rect(0, 0, 4, 8))
  for y in 0..<h {
    for x in 0..<w {
      assert_eq(frame.color_index_at(x, y).to_int(), y)
    }
  }
}

///|
test "reader decodes GIF87a" {
  let w = 4
  let h = 8
  let stored : Array[Byte] = []
  for row in 0..<h {
    for _ in 0..<w {
      stored.push(row.to_byte())
    }
  }
  let bytes = synthetic_gif_bytes(
    [b'G', b'I', b'F', b'8', b'7', b'a'],
    false,
    stored,
    w,
    h,
    3,
  )
  let g = decode_synthetic(bytes)
  assert_eq(g.image.length(), 1)
  let frame = g.image[0]
  assert_true(frame.rect == @image.rect(0, 0, 4, 8))
  for y in 0..<h {
    for x in 0..<w {
      assert_eq(frame.color_index_at(x, y).to_int(), y)
    }
  }
}
