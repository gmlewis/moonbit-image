///|
using @gif {
  type GIF,
  type Options,
  encode,
  encode_all,
  decode_all,
  decode,
  decode_config,
  disposal_background,
  disposal_none,
  disposal_previous,
  build_palette,
  quantize_rgba,
  diff_frame,
}

///|
fn test_gray_palette(n : Int32) -> @color.Palette {
  let colors : Array[&@color.Color] = []
  for i in 0..<n {
    let v = i.to_byte()
    colors.push(@color.RGBA::new(v, v, v, 255))
  }
  @color.Palette::from(colors)
}

///|
fn test_frame(r : @image.Rectangle, p : @color.Palette) -> @image.Paletted {
  let img = @image.Paletted::new(r, p) catch { _ => abort("bad rect") }
  let n = p.length()
  for y in r.min.y..<r.max.y {
    for x in r.min.x..<r.max.x {
      img.set_color_index(x, y, ((x + y) % n).to_byte())
    }
  }
  img
}

///|
fn test_encode_all(g : GIF) -> Array[Byte]? {
  let buf = @io.Buffer::new()
  match encode_all(buf, g) {
    None => Some(buf.to_bytes().to_array())
    Some(e) => {
      let _ = e
      None
    }
  }
}

///|
fn test_encode_all_ok(g : GIF) -> Array[Byte] {
  match test_encode_all(g) {
    Some(b) => b
    None => abort("unexpected encode_all failure")
  }
}

///|
fn test_bytes_equal_range(
  data : Array[Byte],
  start : Int32,
  expect : Array[Byte],
) -> Bool {
  if start + expect.length() > data.length() {
    return false
  }
  for i in 0..<expect.length() {
    if data[start + i] != expect[i] {
      return false
    }
  }
  true
}

///|
test "writer header, LSD, GCT, and trailer" {
  let colors : Array[&@color.Color] = [
    @color.RGBA::new(10, 20, 30, 255),
    @color.RGBA::new(40, 50, 60, 255),
    @color.RGBA::new(70, 80, 90, 255),
    @color.RGBA::new(100, 110, 120, 255),
  ]
  let palette = @color.Palette::from(colors)
  let frame = test_frame(@image.rect(0, 0, 2, 2), palette)
  let g : GIF = {
    image: [frame],
    delay: [0],
    loop_count: -1,
    disposal: [],
    config: { color_model: palette, width: 2, height: 2, },
    background_index: 2,
  }
  let data = test_encode_all_ok(g)
  assert_true(
    test_bytes_equal_range(data, 0, [b'G', b'I', b'F', b'8', b'9', b'a']),
  )
  assert_eq(data[6].to_int(), 2)
  assert_eq(data[7].to_int(), 0)
  assert_eq(data[8].to_int(), 2)
  assert_eq(data[9].to_int(), 0)
  assert_eq(data[10].to_int() & 0x80, 0x80)
  assert_eq(data[10].to_int() & 0x08, 0)
  assert_eq(data[10].to_int() & 0x07, 1)
  assert_eq(data[11].to_int(), 2)
  assert_eq(data[12].to_int(), 0)
  assert_true(
    test_bytes_equal_range(data, 13, [
      b'\x0a', b'\x14', b'\x1e', b'\x28', b'\x32', b'\x3c', b'\x46', b'\x50', b'\x5a',
      b'\x64', b'\x6e', b'\x78',
    ]),
  )
  // No NETSCAPE2.0 extension when loop_count is -1.
  assert_eq(data[25].to_int(), 0x21)
  assert_eq(data[26].to_int(), 0xF9)
  assert_eq(data[data.length() - 1].to_int(), 0x3B)
}

///|
test "writer netscape loop count" {
  let palette = test_gray_palette(4)
  for loop_count in [0, 3] {
    let frame = test_frame(@image.rect(0, 0, 2, 2), palette)
    let g : GIF = {
      image: [frame],
      delay: [0],
      loop_count,
      disposal: [],
      config: { color_model: palette, width: 2, height: 2, },
      background_index: 0,
    }
    let data = test_encode_all_ok(g)
    assert_eq(data[25].to_int(), 0x21)
    assert_eq(data[26].to_int(), 0xFF)
    assert_eq(data[27].to_int(), 0x0B)
    assert_true(
      test_bytes_equal_range(data, 28, [
        b'N', b'E', b'T', b'S', b'C', b'A', b'P', b'E', b'2', b'.', b'0',
      ]),
    )
    assert_eq(data[39].to_int(), 0x03)
    assert_eq(data[40].to_int(), 0x01)
    assert_eq(data[41].to_int(), loop_count & 0xFF)
    assert_eq(data[42].to_int(), (loop_count >> 8) & 0xFF)
    assert_eq(data[43].to_int(), 0x00)
    // GCE follows the NETSCAPE2.0 extension.
    assert_eq(data[44].to_int(), 0x21)
    assert_eq(data[45].to_int(), 0xF9)
  }
}

///|
test "writer GCE delay, disposal, transparency" {
  let opaque_palette = test_gray_palette(4)
  let colors : Array[&@color.Color] = []
  for i in 0..<4 {
    let v = i.to_byte()
    if i == 3 {
      colors.push(@color.RGBA::new(0, 0, 0, 0))
    } else {
      colors.push(@color.RGBA::new(v, v, v, 255))
    }
  }
  let transparent = @color.Palette::from(colors)
  for with_alpha in [false, true] {
    let palette = if with_alpha { transparent } else { opaque_palette }
    let frame = test_frame(@image.rect(0, 0, 2, 2), palette)
    let g : GIF = {
      image: [frame],
      delay: [25],
      loop_count: -1,
      disposal: [disposal_background],
      config: { color_model: palette, width: 2, height: 2, },
      background_index: 0,
    }
    let data = test_encode_all_ok(g)
    let off = 25
    assert_eq(data[off].to_int(), 0x21)
    assert_eq(data[off + 1].to_int(), 0xF9)
    assert_eq(data[off + 2].to_int(), 0x04)
    let expected_flags = if with_alpha {
      (disposal_background.to_int() << 2) | 1
    } else {
      disposal_background.to_int() << 2
    }
    assert_eq(data[off + 3].to_int(), expected_flags)
    assert_eq(data[off + 4].to_int(), 25)
    assert_eq(data[off + 5].to_int(), 0)
    assert_eq(data[off + 6].to_int(), if with_alpha { 3 } else { 0 })
    assert_eq(data[off + 7].to_int(), 0)
  }
}

///|
test "writer subrect and shared GCT omits LCT" {
  let palette = test_gray_palette(4)
  let equal_copy = test_gray_palette(4)
  let frame = test_frame(@image.rect(5, 7, 10, 12), equal_copy)
  let g : GIF = {
    image: [frame],
    delay: [10],
    loop_count: -1,
    disposal: [],
    config: { color_model: palette, width: 20, height: 20, },
    background_index: 0,
  }
  let data = test_encode_all_ok(g)
  let off = 13 + 12 + 8
  assert_eq(data[off].to_int(), 0x2C)
  assert_eq(data[off + 1].to_int(), 5)
  assert_eq(data[off + 2].to_int(), 0)
  assert_eq(data[off + 3].to_int(), 7)
  assert_eq(data[off + 4].to_int(), 0)
  assert_eq(data[off + 5].to_int(), 5)
  assert_eq(data[off + 6].to_int(), 0)
  assert_eq(data[off + 7].to_int(), 5)
  assert_eq(data[off + 8].to_int(), 0)
  assert_eq(data[off + 9].to_int(), 0)
  assert_eq(data[off + 10].to_int(), 2)
}

///|
test "writer differing frame palette writes LCT" {
  let palette = test_gray_palette(4)
  let other_colors : Array[&@color.Color] = [
    @color.RGBA::new(200, 0, 0, 255),
    @color.RGBA::new(0, 200, 0, 255),
    @color.RGBA::new(0, 0, 200, 255),
    @color.RGBA::new(200, 200, 0, 255),
  ]
  let other = @color.Palette::from(other_colors)
  let frame = test_frame(@image.rect(0, 0, 2, 2), other)
  let g : GIF = {
    image: [frame],
    delay: [0],
    loop_count: -1,
    disposal: [],
    config: { color_model: palette, width: 2, height: 2, },
    background_index: 0,
  }
  let data = test_encode_all_ok(g)
  let off = 13 + 12 + 8
  assert_eq(data[off + 9].to_int() & 0x80, 0x80)
  assert_eq(data[off + 9].to_int() & 0x07, 1)
  assert_eq(data[off + 10].to_int(), 200)
  assert_eq(data[off + 11].to_int(), 0)
  assert_eq(data[off + 12].to_int(), 0)
  let mcs_off = off + 10 + 12
  assert_eq(data[mcs_off].to_int(), 2)
}

///|
test "writer min code size from palette length" {
  let palette128 = test_gray_palette(128)
  let frame = test_frame(@image.rect(0, 0, 4, 4), palette128)
  let g : GIF = {
    image: [frame],
    delay: [0],
    loop_count: -1,
    disposal: [],
    config: { color_model: palette128, width: 4, height: 4, },
    background_index: 0,
  }
  let data = test_encode_all_ok(g)
  let mcs_off = 13 + 3 * 128 + 8 + 10
  assert_eq(data[mcs_off].to_int(), 7)
  let palette129 = test_gray_palette(129)
  let frame2 = test_frame(@image.rect(0, 0, 4, 4), palette129)
  let g2 : GIF = {
    image: [frame2],
    delay: [0],
    loop_count: -1,
    disposal: [],
    config: { color_model: palette129, width: 4, height: 4, },
    background_index: 0,
  }
  let data2 = test_encode_all_ok(g2)
  let mcs_off2 = 13 + 3 * 256 + 8 + 10
  assert_eq(data2[mcs_off2].to_int(), 8)
}

///|
test "writer validates inputs" {
  let palette = test_gray_palette(4)
  let frame = test_frame(@image.rect(0, 0, 2, 2), palette)
  // Empty frames.
  let g_empty : GIF = {
    image: [],
    delay: [],
    loop_count: -1,
    disposal: [],
    config: { color_model: palette, width: 2, height: 2, },
    background_index: 0,
  }
  assert_true(test_encode_all(g_empty) is None)
  // Mismatched delay length.
  let g_delay : GIF = {
    image: [frame],
    delay: [0, 1],
    loop_count: -1,
    disposal: [],
    config: { color_model: palette, width: 2, height: 2, },
    background_index: 0,
  }
  assert_true(test_encode_all(g_delay) is None)
  // Mismatched disposal length.
  let g_disp : GIF = {
    image: [frame],
    delay: [0],
    loop_count: -1,
    disposal: [disposal_none, disposal_none],
    config: { color_model: palette, width: 2, height: 2, },
    background_index: 0,
  }
  assert_true(test_encode_all(g_disp) is None)
  // Out-of-bounds frame.
  let bad = test_frame(@image.rect(1, 1, 5, 5), palette)
  let g_oob : GIF = {
    image: [bad],
    delay: [0],
    loop_count: -1,
    disposal: [],
    config: { color_model: palette, width: 4, height: 4, },
    background_index: 0,
  }
  assert_true(test_encode_all(g_oob) is None)
  // Empty palette.
  let empty_palette = @color.Palette::new_empty()
  let g_nopal : GIF = {
    image: [],
    delay: [],
    loop_count: -1,
    disposal: [],
    config: { color_model: empty_palette, width: 2, height: 2, },
    background_index: 0,
  }
  assert_true(test_encode_all(g_nopal) is None)
  // Invalid dimensions.
  let g_dim : GIF = {
    image: [frame],
    delay: [0],
    loop_count: -1,
    disposal: [],
    config: { color_model: palette, width: 0, height: 2, },
    background_index: 0,
  }
  assert_true(test_encode_all(g_dim) is None)
}

///|
test "encode single frame options and transparency" {
  let img = @image.RGBA::new(@image.rect(0, 0, 16, 16)) catch {
    _ => abort("bad rect")
  }
  for y in 0..<16 {
    for x in 0..<16 {
      let c = if (x + y) % 5 == 0 {
        @color.RGBA::new(0, 0, 0, 0)
      } else if (x + y) % 5 == 1 {
        @color.RGBA::new(200, 20, 30, 255)
      } else if (x + y) % 5 == 2 {
        @color.RGBA::new(20, 200, 30, 255)
      } else if (x + y) % 5 == 3 {
        @color.RGBA::new(30, 20, 200, 255)
      } else {
        @color.RGBA::new(220, 220, 20, 255)
      }
      img.set_rgba(x, y, c)
    }
  }
  let buf = @io.Buffer::new()
  assert_true(encode(buf, img) is None)
  let reader = @io.Buffer::from_slice(@io.Slice::new(buf.to_bytes().to_array()))
  let (g, err) = decode_all(reader)
  assert_true(err is None)
  assert_eq(g.config.width, 16)
  assert_eq(g.config.height, 16)
  assert_eq(g.image.length(), 1)
  let fr = g.image[0]
  assert_true(fr.rect == @image.rect(0, 0, 16, 16))
  for y in 0..<16 {
    for x in 0..<16 {
      let src = img.rgba_at(x, y)
      let dst = @color.RGBA::from(fr.at(x, y))
      assert_eq(src.a.to_int(), dst.a.to_int())
      if src.a != 0 {
        assert_eq(src.r, dst.r)
        assert_eq(src.g, dst.g)
        assert_eq(src.b, dst.b)
      }
    }
  }
  let q = @io.Buffer::new()
  assert_true(encode(q, img, o=Options::new(num_colors=4)) is None)
  assert_eq(Options::new().num_colors, 256)
  assert_eq(Options::new(num_colors=0).num_colors, 1)
  assert_eq(Options::new(num_colors=999).num_colors, 256)
}

///|
test "128 color gif is smaller than 256 color gif" {
  let p128 = test_gray_palette(128)
  let p256 = test_gray_palette(256)
  let f128 = @image.Paletted::new(@image.rect(0, 0, 32, 32), p128) catch {
    _ => abort("bad rect")
  }
  let f256 = @image.Paletted::new(@image.rect(0, 0, 32, 32), p256) catch {
    _ => abort("bad rect")
  }
  for y in 0..<32 {
    for x in 0..<32 {
      let idx = ((x * 7 + y * 13) % 128).to_byte()
      f128.set_color_index(x, y, idx)
      f256.set_color_index(x, y, idx)
    }
  }
  let g128 : GIF = {
    image: [f128],
    delay: [0],
    loop_count: -1,
    disposal: [],
    config: { color_model: p128, width: 32, height: 32, },
    background_index: 0,
  }
  let g256 : GIF = {
    image: [f256],
    delay: [0],
    loop_count: -1,
    disposal: [],
    config: { color_model: p256, width: 32, height: 32, },
    background_index: 0,
  }
  let d128 = test_encode_all_ok(g128)
  let d256 = test_encode_all_ok(g256)
  assert_eq(d128[13 + 3 * 128 + 8 + 10].to_int(), 7)
  assert_eq(d256[13 + 3 * 256 + 8 + 10].to_int(), 8)
  assert_true(d128.length() < d256.length())
}
