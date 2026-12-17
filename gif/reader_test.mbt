///|
fn reader_palette(n : Int32) -> @color.Palette {
  let colors : Array[&@color.Color] = []
  for i in 0..<n {
    if i == n - 1 {
      colors.push(@color.RGBA::new(0, 0, 0, 0))
    } else {
      let v = (i * 31 % 256).to_byte()
      colors.push(
        @color.RGBA::new(v, (i * 7 % 256).to_byte(), i.to_byte(), 255),
      )
    }
  }
  @color.Palette::from(colors)
}

///|
fn reader_frame(
  r : @image.Rectangle,
  p : @color.Palette,
  seed : Int32,
) -> @image.Paletted {
  let img = @image.Paletted::new(r, p) catch { _ => abort("bad rect") }
  let n = p.length()
  let mut k = seed
  for y in r.min.y..<r.max.y {
    for x in r.min.x..<r.max.x {
      k = (k * 33 + 7) & 0x7fff
      img.set_color_index(x, y, (k % n).to_byte())
    }
  }
  img
}

///|
fn reader_roundtrip(g : GIF) -> GIF {
  let buf = @io.Buffer::new()
  match encode_all(buf, g) {
    Some(e) => {
      let _ = e
      abort("encode_all failed")
    }
    None => ()
  }
  let reader = @io.Buffer::from_slice(@io.Slice::new(buf.to_bytes().to_array()))
  let (decoded, err) = decode_all(reader)
  match err {
    Some(e) => {
      let _ = e
      abort("decode_all failed")
    }
    None => ()
  }
  decoded
}

///|
test "reader full roundtrip" {
  let palette = reader_palette(8)
  let frames = [
    reader_frame(@image.rect(0, 0, 12, 10), palette, 1),
    reader_frame(@image.rect(2, 3, 7, 8), palette, 2),
    reader_frame(@image.rect(0, 0, 5, 4), palette, 3),
  ]
  let g : GIF = {
    image: frames,
    delay: [10, 20, 30],
    loop_count: 3,
    disposal: [disposal_none, disposal_background, disposal_previous],
    config: { color_model: palette, width: 12, height: 10, },
    background_index: 5,
  }
  let decoded = reader_roundtrip(g)
  assert_eq(decoded.config.width, 12)
  assert_eq(decoded.config.height, 10)
  assert_eq(decoded.image.length(), 3)
  assert_eq(decoded.delay, [10, 20, 30])
  assert_eq(decoded.disposal, [
    disposal_none, disposal_background, disposal_previous,
  ])
  assert_eq(decoded.loop_count, 3)
  assert_eq(decoded.background_index.to_int(), 5)
  let dp = decoded.config.color_model.get_palette().unwrap()
  assert_eq(dp.length(), 8)
  for i in 0..<8 {
    let a = @color.RGBA::from(palette.0[i])
    let b = @color.RGBA::from(dp.0[i])
    assert_eq(a.r, b.r)
    assert_eq(a.g, b.g)
    assert_eq(a.b, b.b)
  }
  for fi in 0..<3 {
    let src = frames[fi]
    let dst = decoded.image[fi]
    assert_true(dst.rect == src.rect)
    let r = src.rect
    for y in r.min.y..<r.max.y {
      for x in r.min.x..<r.max.x {
        assert_eq(
          dst.color_index_at(x, y).to_int(),
          src.color_index_at(x, y).to_int(),
        )
      }
    }
  }
}

///|
test "reader loop counts" {
  let palette = reader_palette(4)
  let frame = reader_frame(@image.rect(0, 0, 3, 3), palette, 9)
  for loop_count in [-1, 0, 7] {
    let g : GIF = {
      image: [frame],
      delay: [0],
      loop_count,
      disposal: [],
      config: { color_model: palette, width: 3, height: 3, },
      background_index: 0,
    }
    let decoded = reader_roundtrip(g)
    assert_eq(decoded.loop_count, loop_count)
  }
}

///|
test "reader decode first frame and decode_config" {
  let palette = reader_palette(4)
  let frame = reader_frame(@image.rect(0, 0, 4, 4), palette, 5)
  let g : GIF = {
    image: [frame],
    delay: [0],
    loop_count: -1,
    disposal: [],
    config: { color_model: palette, width: 4, height: 4, },
    background_index: 0,
  }
  let buf = @io.Buffer::new()
  assert_true(encode_all(buf, g) is None)
  let bytes = buf.to_bytes().to_array()
  let r1 = @io.Buffer::from_slice(@io.Slice::new(bytes))
  let (img, err) = decode(r1)
  assert_true(err is None)
  assert_eq(img.bounds().dx(), 4)
  assert_eq(img.bounds().dy(), 4)
  for y in 0..<4 {
    for x in 0..<4 {
      assert_eq(
        img.color_index_at(x, y).to_int(),
        frame.color_index_at(x, y).to_int(),
      )
    }
  }
  let r2 = @io.Buffer::from_slice(@io.Slice::new(bytes))
  let (cfg, err2) = decode_config(r2)
  assert_true(err2 is None)
  assert_eq(cfg.width, 4)
  assert_eq(cfg.height, 4)
  assert_eq(cfg.color_model.name(), "Paletted")
  assert_eq(cfg.color_model.get_palette().unwrap().length(), 4)
}

///|
test "reader rejects truncated and corrupt streams" {
  let palette = reader_palette(4)
  let frame = reader_frame(@image.rect(0, 0, 8, 8), palette, 11)
  let g : GIF = {
    image: [frame],
    delay: [0],
    loop_count: -1,
    disposal: [],
    config: { color_model: palette, width: 8, height: 8, },
    background_index: 0,
  }
  let buf = @io.Buffer::new()
  assert_true(encode_all(buf, g) is None)
  let bytes = buf.to_bytes().to_array()
  for cut in [0, 3, 6, 12, 20, 40, bytes.length() / 2, bytes.length() - 1] {
    let truncated : Array[Byte] = []
    for i in 0..<cut {
      if i < bytes.length() {
        truncated.push(bytes[i])
      }
    }
    let r = @io.Buffer::from_slice(@io.Slice::new(truncated))
    let (_, err) = decode_all(r)
    assert_true(err is Some(_))
  }
  let bad = bytes.copy()
  bad[0] = b'X'
  let rb = @io.Buffer::from_slice(@io.Slice::new(bad))
  let (_, errb) = decode_all(rb)
  assert_true(errb is Some(_))
}
